//! Session lock screen.
//!
//! The compositor owns the lock: while it is set, no input reaches a client
//! (keys, pointer, scroll), game surfaces drawn over the Flutter frame are
//! hidden, and only a successful PAM transaction (or logind's `Unlock`) clears
//! it. The shell only draws the lock screen and relays what the user types, so
//! a stuck or restarting shell can never leave the session open.
//!
//! See `docs/specifications/lock_screen.md`.

use std::path::Path;
use std::time::Duration;

use serde_json::json;
use smithay::reexports::calloop::channel;
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::calloop::RegistrationToken;
use smithay::utils::{IsAlive, Logical, Point, SERIAL_COUNTER};
use tracing::{info, warn};

use crate::backend::Backend;
use crate::focus::{KeyboardFocusTarget, PointerFocusTarget};
use crate::state::State;

mod dbus;
pub mod pam;

use dbus::{LockDbusCommand, LockDbusEvent};
use pam::{AuthEvent, AuthMessage, AuthOutcome, AuthSource, Responder};

/// Consecutive fingerprint transactions that may end without success before
/// the reader is left alone. A failed password attempt re-arms it.
const FINGERPRINT_ATTEMPTS: u32 = 3;

/// Grace between the shell reporting the lock screen drawn and the suspend
/// going ahead, so the frame reaches the panel first.
const SLEEP_RELEASE_DELAY: Duration = Duration::from_millis(150);

/// Upper bound on how long a pending suspend waits for the shell to draw the
/// lock screen. The compositor owns the lock, so a blanked panel, a slow frame
/// or a restarting shell must not spend logind's whole `InhibitDelayMaxSec`
/// before the machine may sleep.
const SLEEP_DRAW_GRACE: Duration = Duration::from_millis(500);

pub struct LockState {
    locked: bool,
    /// Bumped on every lock and unlock; worker messages from an older
    /// generation are dropped.
    generation: u64,
    user_name: String,
    real_name: String,
    /// Keyboard focus the lock took away, restored on unlock.
    saved_keyboard_focus: Option<KeyboardFocusTarget>,
    password: Option<Responder>,
    /// Whether the current password transaction asked something. A stack that
    /// fails without prompting (a broken PAM file) is not restarted on its own,
    /// or it would spin.
    password_prompted: bool,
    /// The prompt the password stack is waiting on, replayed to a restarted
    /// shell.
    pending_prompt: Option<(String, bool)>,
    /// An answer typed while no password transaction was waiting; handed to
    /// the next one's first prompt.
    queued_response: Option<String>,
    fingerprint_running: bool,
    fingerprint_failures: u32,
    fingerprint_message: Option<(String, String)>,
    /// Whether a usable fingerprint reader exists, once a transaction has
    /// found out. `Some(false)` keeps a machine without one from D-Bus
    /// activating fprintd on every lock.
    fingerprint_available: Option<bool>,
    /// The shell has drawn the lock screen of this generation.
    shown: bool,
    /// A suspend is waiting for the lock screen, bounded by
    /// [`SLEEP_DRAW_GRACE`].
    sleep_pending: bool,
    /// The timer that will release logind's sleep inhibitor if the shell
    /// never draws the lock screen. Cancelled when the shell reports the
    /// screen drawn first, so it cannot release a later suspend's inhibitor.
    sleep_release_token: Option<RegistrationToken>,
    auth_events: channel::Sender<AuthMessage>,
    dbus: Option<async_channel::Sender<LockDbusCommand>>,
}

impl LockState {
    pub fn new<BackendData: Backend + 'static>(
        loop_handle: &smithay::reexports::calloop::LoopHandle<'static, State<BackendData>>,
    ) -> Self {
        let (auth_events, auth_receiver) = channel::channel::<AuthMessage>();
        loop_handle
            .insert_source(auth_receiver, |event, _, state: &mut State<BackendData>| {
                if let channel::Event::Msg(message) = event {
                    on_auth_message(state, message);
                }
            })
            .expect("Failed to register the lock screen PAM source");

        let dbus = BackendData::RUNS_PORTAL_BACKEND.then(|| {
            let (events, receiver) = channel::channel::<LockDbusEvent>();
            loop_handle
                .insert_source(receiver, |event, _, state: &mut State<BackendData>| {
                    if let channel::Event::Msg(event) = event {
                        on_dbus_event(state, event);
                    }
                })
                .expect("Failed to register the logind lock source");
            dbus::spawn(events)
        });

        let (user_name, real_name) = pam::current_user();
        Self {
            locked: false,
            generation: 0,
            user_name,
            real_name,
            saved_keyboard_focus: None,
            password: None,
            password_prompted: false,
            pending_prompt: None,
            queued_response: None,
            fingerprint_running: false,
            fingerprint_failures: 0,
            fingerprint_message: None,
            fingerprint_available: None,
            shown: false,
            sleep_pending: false,
            sleep_release_token: None,
            auth_events,
            dbus,
        }
    }

    pub fn is_locked(&self) -> bool {
        self.locked
    }

    fn command(&self, command: LockDbusCommand) {
        if let Some(dbus) = &self.dbus {
            let _ = dbus.try_send(command);
        }
    }

    /// Records a keyboard focus requested while locked, so unlocking lands on
    /// the window the user (or the shell) picked last.
    pub fn defer_keyboard_focus(&mut self, target: Option<KeyboardFocusTarget>) {
        self.saved_keyboard_focus = target;
    }

    /// Forgets a deferred focus that pointed at `target`.
    pub fn forget_keyboard_focus(&mut self, target: &KeyboardFocusTarget) {
        if self.saved_keyboard_focus.as_ref() == Some(target) {
            self.saved_keyboard_focus = None;
        }
    }

    /// Drops the focus to restore on unlock when it is the window displayed
    /// by `surface`, whatever its role (Wayland or X11).
    pub fn forget_keyboard_focus_for_surface(
        &mut self,
        surface: &smithay::reexports::wayland_server::protocol::wl_surface::WlSurface,
    ) {
        use smithay::wayland::seat::WaylandFocus;
        if self
            .saved_keyboard_focus
            .as_ref()
            .is_some_and(|focus| focus.wl_surface().as_deref() == Some(surface))
        {
            self.saved_keyboard_focus = None;
        }
    }
}

impl<BackendData: Backend + 'static> State<BackendData> {
    pub fn is_locked(&self) -> bool {
        self.lock.is_locked()
    }

    /// Whether input is routed straight to the gaming-mode client. Never while
    /// locked: the lock screen takes the input back.
    pub fn gaming_input_active(&self) -> bool {
        self.meta_window_state.meta_window_in_gaming_mode.is_some() && !self.is_locked()
    }

    /// Whether touchpad swipes drive the shell (3-finger navigation, 4-finger
    /// overview). Not in a locked session, a game that owns the input, or a
    /// frozen screenshot selection.
    pub fn shell_gestures_allowed(&self) -> bool {
        !self.is_locked() && !self.gaming_input_active() && self.capture_state.session.is_none()
    }

    /// Whether touchpad pinches reach the client under the pointer. Not in a
    /// locked session or a frozen screenshot selection, which have no valid
    /// client target.
    pub fn client_gestures_allowed(&self) -> bool {
        !self.is_locked() && self.capture_state.session.is_none()
    }

    /// The pointer focus handed to Smithay. `None` while locked, so clients
    /// get a leave and no motion, button or scroll.
    pub fn client_pointer_focus(&self) -> Option<(PointerFocusTarget, Point<f64, Logical>)> {
        if self.is_locked() {
            None
        } else {
            self.pointer_focus.clone()
        }
    }
}

/// Locks the session. Idempotent.
///
/// `authenticate` starts the PAM stacks. A sleep-triggered lock passes
/// `false`: the machine is about to suspend, so the readers start after the
/// resume instead (see [`on_resume`]). Opening them on the way into suspend
/// would be frozen with the rest of the machine and can wake it right back up,
/// as fingerprint readers are often wakeup devices.
pub fn lock<BackendData: Backend + 'static>(state: &mut State<BackendData>, authenticate: bool) {
    if state.lock.locked {
        return;
    }
    info!("Locking the session");
    state.lock.locked = true;
    state.lock.generation += 1;
    state.lock.shown = false;
    state.lock.fingerprint_failures = 0;
    state.lock.fingerprint_message = None;
    state.lock.queued_response = None;

    // Take every input path away from clients.
    if state.capture_state.session.is_some() {
        crate::capture::cancel_capture_session(state);
    }
    state.end_floating_move();
    state.end_floating_resize();
    state.cancel_client_touches();
    crate::keyboard::release_game_mode_forwarded_keys(state);
    crate::vault::manager::session_locked(state);
    state.super_key_forwarding.clear();
    let keyboard = state.keyboard.clone();
    state.lock.saved_keyboard_focus = keyboard.current_focus();
    keyboard.set_focus(state, None, SERIAL_COUNTER.next_serial());
    state.refresh_pointer_focus();

    if authenticate {
        start_password(state);
        start_fingerprint(state);
    } else {
        // No transaction while the machine is on its way to sleep: it would
        // be frozen with the rest of userspace and unusable on resume.
        state.lock.password = None;
        state.lock.pending_prompt = None;
    }
    notify_lock_state(state);
    state.lock.command(LockDbusCommand::SetLockedHint(true));
    state.request_render();
}

/// Unlocks the session. Only called after a successful PAM transaction or on
/// logind's `Unlock`.
fn unlock<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if !state.lock.locked {
        return;
    }
    info!("Unlocking the session");
    state.lock.locked = false;
    state.lock.generation += 1;
    // Dropping the responder cancels a password transaction waiting on its
    // prompt. A fingerprint transaction ends on its own timeout; its result is
    // stale by then.
    state.lock.password = None;
    state.lock.pending_prompt = None;
    state.lock.queued_response = None;
    state.lock.fingerprint_running = false;
    state.lock.fingerprint_message = None;
    state.lock.sleep_pending = false;
    cancel_sleep_release(state);

    // A game takes the keys straight from here on: Flutter must not keep
    // believing the keys it saw on the lock screen are held.
    if state.meta_window_state.meta_window_in_gaming_mode.is_some() {
        crate::keyboard::release_flutter_keys(state);
    }
    if let Some(target) = state.lock.saved_keyboard_focus.take() {
        if target.alive() {
            let keyboard = state.keyboard.clone();
            keyboard.set_focus(state, Some(target), SERIAL_COUNTER.next_serial());
        }
    }
    state.refresh_pointer_focus();

    notify_lock_state(state);
    state.lock.command(LockDbusCommand::SetLockedHint(false));
    state.request_render();
}

fn start_password<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    state.lock.password_prompted = false;
    state.lock.pending_prompt = None;
    state.lock.password = Some(pam::spawn(
        AuthSource::Password,
        password_service(),
        state.lock.user_name.clone(),
        state.lock.generation,
        state.lock.auth_events.clone(),
    ));
}

fn start_fingerprint<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if !fingerprint_allowed(
        state.lock.fingerprint_available,
        state.lock.fingerprint_running,
        state.lock.fingerprint_failures,
    ) || !service_installed(pam::FINGERPRINT_SERVICE)
    {
        return;
    }
    state.lock.fingerprint_running = true;
    // The fingerprint stack never prompts: it has no responder to keep.
    drop(pam::spawn(
        AuthSource::Fingerprint,
        pam::FINGERPRINT_SERVICE,
        state.lock.user_name.clone(),
        state.lock.generation,
        state.lock.auth_events.clone(),
    ));
}

/// Whether a new fingerprint transaction may start: a reader exists (or the
/// question has not been answered yet), none is running, and the attempt
/// budget is not spent.
fn fingerprint_allowed(available: Option<bool>, running: bool, failures: u32) -> bool {
    available != Some(false) && !running && failures < FINGERPRINT_ATTEMPTS
}

/// The password stack's PAM service. Without our own file (a development
/// build that was never installed), the system `login` service still
/// authenticates the user: falling back to it keeps a developer from being
/// locked out of their own session.
fn password_service() -> &'static str {
    if service_installed(pam::PASSWORD_SERVICE) {
        pam::PASSWORD_SERVICE
    } else {
        warn!(
            "PAM service '{}' is not installed; the lock screen uses 'login'",
            pam::PASSWORD_SERVICE
        );
        "login"
    }
}

/// Whether a PAM service file exists in one of Linux-PAM's lookup directories.
fn service_installed(service: &str) -> bool {
    ["/etc/pam.d", "/usr/lib/pam.d", "/usr/etc/pam.d"]
        .iter()
        .any(|directory| Path::new(directory).join(service).is_file())
}

/// The shell answered the password prompt.
pub fn respond<BackendData: Backend + 'static>(state: &mut State<BackendData>, response: String) {
    if !state.lock.locked {
        return;
    }
    if state.lock.pending_prompt.take().is_some() {
        if let Some(responder) = &state.lock.password {
            if responder.respond(response) {
                return;
            }
        }
        return;
    }
    // No transaction is waiting (it ended without prompting): run a fresh one
    // and hand it this answer.
    state.lock.queued_response = Some(response);
    if state.lock.password.is_none() {
        start_password(state);
    }
}

/// The shell drew the lock screen: a suspend waiting for it may go ahead.
pub fn on_shown<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if !state.lock.locked {
        return;
    }
    state.lock.shown = true;
    if state.lock.sleep_pending {
        state.lock.sleep_pending = false;
        release_sleep_after(state, SLEEP_RELEASE_DELAY);
    }
}

/// Releases logind's sleep delay inhibitor after `delay`, clearing the pending
/// flag. Cancels a previous grace timer first: a release must not outlive the
/// sleep it was armed for, or it would release the inhibitor taken after the
/// next resume.
fn release_sleep_after<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    delay: Duration,
) {
    cancel_sleep_release(state);
    let scheduled = state.loop_handle.insert_source(
        Timer::from_duration(delay),
        |_, _, state: &mut State<BackendData>| {
            state.lock.sleep_release_token = None;
            state.lock.sleep_pending = false;
            state.lock.command(LockDbusCommand::ReleaseSleepInhibitor);
            TimeoutAction::Drop
        },
    );
    match scheduled {
        Ok(token) => state.lock.sleep_release_token = Some(token),
        Err(_) => {
            state.lock.sleep_pending = false;
            state.lock.command(LockDbusCommand::ReleaseSleepInhibitor);
        }
    }
}

/// Cancels the pending draw-grace release, if any.
fn cancel_sleep_release<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if let Some(token) = state.lock.sleep_release_token.take() {
        state.loop_handle.remove(token);
    }
}

/// What a `PrepareForSleep` does about logind's delay inhibitor.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SleepRelease {
    /// The lock screen is already on screen: let the suspend go ahead.
    Immediate,
    /// Lock without starting PAM and give the shell the draw grace to put the
    /// lock screen on screen, then release the inhibitor regardless.
    AfterDrawGrace,
}

fn sleep_release(locked: bool, shown: bool) -> SleepRelease {
    if locked && shown {
        SleepRelease::Immediate
    } else {
        SleepRelease::AfterDrawGrace
    }
}

fn on_dbus_event<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    event: LockDbusEvent,
) {
    match event {
        LockDbusEvent::Lock => lock(state, true),
        LockDbusEvent::Unlock => unlock(state),
        LockDbusEvent::PrepareForSleep => {
            match sleep_release(state.lock.locked, state.lock.shown) {
                SleepRelease::Immediate => {
                    state.lock.sleep_pending = false;
                    cancel_sleep_release(state);
                    state.lock.command(LockDbusCommand::ReleaseSleepInhibitor);
                }
                SleepRelease::AfterDrawGrace => {
                    state.lock.sleep_pending = true;
                    lock(state, false);
                    release_sleep_after(state, SLEEP_DRAW_GRACE);
                }
            }
        }
        LockDbusEvent::Resumed => on_resume(state),
    }
}

/// logind resumed from suspend.
///
/// The logind thread has already re-armed the sleep inhibitor, so clear the
/// pending flag: a stale one would release that fresh inhibitor on the next
/// `lock_screen_shown`.
fn on_resume<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    state.lock.sleep_pending = false;
    cancel_sleep_release(state);
    if !state.lock.locked {
        return;
    }
    // A sleep-triggered lock skipped PAM; start it now, or the lock screen
    // would have no way to authenticate. A transaction that was already
    // running (a manual lock before the suspend) is left alone so its pending
    // prompt is not replaced.
    if state.lock.password.is_none() {
        start_password(state);
    }
    start_fingerprint(state);
}

fn on_auth_message<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    message: AuthMessage,
) {
    if !state.lock.locked || message.generation != state.lock.generation {
        return;
    }
    match (message.source, message.event) {
        (AuthSource::Password, AuthEvent::Prompt { message, echo }) => {
            state.lock.password_prompted = true;
            if let Some(response) = state.lock.queued_response.take() {
                if let Some(responder) = &state.lock.password {
                    responder.respond(response);
                }
                return;
            }
            state.lock.pending_prompt = Some((message.clone(), echo));
            send_auth_message(state, AuthSource::Password, "prompt", &message, echo);
        }
        (AuthSource::Password, AuthEvent::Info(text)) => {
            send_auth_message(state, AuthSource::Password, "info", &text, false);
        }
        (AuthSource::Password, AuthEvent::Error(text)) => {
            send_auth_message(state, AuthSource::Password, "error", &text, false);
        }
        (AuthSource::Password, AuthEvent::Finished(outcome)) => {
            state.lock.password = None;
            state.lock.pending_prompt = None;
            state.lock.queued_response = None;
            match outcome {
                AuthOutcome::Success => unlock(state),
                outcome => {
                    let text = match &outcome {
                        AuthOutcome::Failed(text) => text.clone(),
                        _ => String::new(),
                    };
                    send_auth_message(state, AuthSource::Password, "failed", &text, false);
                    // A typed attempt re-arms the fingerprint reader.
                    state.lock.fingerprint_failures = 0;
                    start_fingerprint(state);
                    if state.lock.password_prompted {
                        start_password(state);
                    } else {
                        warn!(?outcome, "The password stack failed without prompting");
                    }
                }
            }
        }
        (AuthSource::Fingerprint, AuthEvent::Prompt { .. }) => {
            // Nothing answers fingerprint prompts; the responder is gone, so
            // the transaction is cancelled on its own.
        }
        (AuthSource::Fingerprint, AuthEvent::Info(text)) => {
            state.lock.fingerprint_message = Some(("info".into(), text.clone()));
            send_auth_message(state, AuthSource::Fingerprint, "info", &text, false);
        }
        (AuthSource::Fingerprint, AuthEvent::Error(text)) => {
            state.lock.fingerprint_message = Some(("error".into(), text.clone()));
            send_auth_message(state, AuthSource::Fingerprint, "error", &text, false);
        }
        (AuthSource::Fingerprint, AuthEvent::Finished(outcome)) => {
            state.lock.fingerprint_running = false;
            // A transaction that got past the enrollment probe proves a reader
            // exists; `Unavailable` proves the opposite. Remembering the
            // latter stops a machine without one from D-Bus activating fprintd
            // on every lock.
            state.lock.fingerprint_available = Some(outcome != AuthOutcome::Unavailable);
            match outcome {
                AuthOutcome::Success => unlock(state),
                AuthOutcome::Unavailable => {
                    state.lock.fingerprint_failures = FINGERPRINT_ATTEMPTS;
                    state.lock.fingerprint_message = None;
                    send_auth_message(state, AuthSource::Fingerprint, "unavailable", "", false);
                }
                _ => {
                    state.lock.fingerprint_failures += 1;
                    if state.lock.fingerprint_failures < FINGERPRINT_ATTEMPTS {
                        start_fingerprint(state);
                    } else {
                        state.lock.fingerprint_message = None;
                        send_auth_message(state, AuthSource::Fingerprint, "unavailable", "", false);
                    }
                }
            }
        }
    }
}

fn send_auth_message<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    source: AuthSource,
    kind: &str,
    message: &str,
    echo: bool,
) {
    let Some(engine) = state.flutter_engine.as_mut() else {
        return;
    };
    engine.platform_method_channel.invoke_method(
        "lock_auth_update",
        Some(Box::new(json!({
            "source": source.as_str(),
            "kind": kind,
            "message": message,
            "echo": echo,
        }))),
        None,
    );
}

fn notify_lock_state<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let locked = state.lock.locked;
    let user_name = state.lock.user_name.clone();
    let real_name = state.lock.real_name.clone();
    let Some(engine) = state.flutter_engine.as_mut() else {
        return;
    };
    engine.platform_method_channel.invoke_method(
        "lock_state_changed",
        Some(Box::new(json!({
            "locked": locked,
            "userName": user_name,
            "realName": real_name,
        }))),
        None,
    );
}

/// Brings a (re)started shell up to date: the lock state, the prompt the
/// password stack waits on and the last fingerprint message.
pub fn replay_to_shell<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if !state.lock.locked {
        return;
    }
    state.lock.shown = false;
    notify_lock_state(state);
    if let Some((message, echo)) = state.lock.pending_prompt.clone() {
        send_auth_message(state, AuthSource::Password, "prompt", &message, echo);
    }
    if let Some((kind, message)) = state.lock.fingerprint_message.clone() {
        send_auth_message(state, AuthSource::Fingerprint, &kind, &message, false);
    }
}

#[cfg(test)]
mod tests {
    use super::{fingerprint_allowed, sleep_release, SleepRelease, FINGERPRINT_ATTEMPTS};

    #[test]
    fn a_drawn_lock_screen_lets_a_suspend_go_immediately() {
        assert_eq!(sleep_release(true, true), SleepRelease::Immediate);
    }

    #[test]
    fn a_suspend_waits_for_the_shell_only_until_the_draw_grace() {
        // Not locked yet: lock and give the shell the grace to draw.
        assert_eq!(sleep_release(false, false), SleepRelease::AfterDrawGrace);
        // Locked but not redrawn (a blanked panel, a restarting shell): same
        // deadline, or logind waits its whole `InhibitDelayMaxSec`.
        assert_eq!(sleep_release(true, false), SleepRelease::AfterDrawGrace);
    }

    #[test]
    fn a_readerless_machine_never_starts_another_fingerprint_transaction() {
        assert!(!fingerprint_allowed(Some(false), false, 0));
        assert!(fingerprint_allowed(None, false, 0));
        assert!(fingerprint_allowed(Some(true), false, 0));
    }

    #[test]
    fn a_running_or_exhausted_fingerprint_stack_is_left_alone() {
        assert!(!fingerprint_allowed(Some(true), true, 0));
        assert!(!fingerprint_allowed(
            Some(true),
            false,
            FINGERPRINT_ATTEMPTS
        ));
        assert!(fingerprint_allowed(
            Some(true),
            false,
            FINGERPRINT_ATTEMPTS - 1
        ));
    }
}
