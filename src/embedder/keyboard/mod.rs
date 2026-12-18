use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::atomic::Ordering;
use std::time::Duration;

use smithay::backend::input::{InputTime, KeyState};
use smithay::input::keyboard::{KeyboardSource, ModifiersState};
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::calloop::RegistrationToken;
use tracing::{debug, error, trace, warn};
use xkbcommon::xkb::{Keycode, Keysym};

use crate::backend::Backend;
use crate::settings::SuperKey;
use crate::state::State;

pub mod compose;
pub mod key_mapping;
pub mod key_repeater;
pub mod xkb_registry;

#[derive(Copy, Clone)]
pub struct VeshellKeyEvent {
    pub key_code: Keycode,
    pub raw_keysym: Option<Keysym>,
    pub keysym: Keysym,
    pub state: KeyState,
    pub time: InputTime,
    pub mods: ModifiersState,
    pub mods_changed: bool,
    pub synthesized: bool,
}

/// Flutter's id plane for GTK keys its key mapping does not name.
const GTK_PLANE: u64 = 0x01500000000;
/// The bits of a key id that hold the key's value inside its plane.
const KEY_VALUE_MASK: u64 = 0x000ffffffff;

/// The Flutter physical key for an xkb keycode. A keycode the generated
/// mapping does not name gets an id in the GTK plane, as Flutter's GTK
/// embedder does, so any key a device can send reaches the shell: media keys
/// on headsets and convertible-hinge switches emit codes outside the map.
pub(crate) fn flutter_physical_key(key_code: Keycode) -> u64 {
    let raw = key_code.raw() as u64;
    key_mapping::XKB_TO_PHYSICAL_KEY_MAP
        .get(&raw)
        .copied()
        .unwrap_or((raw & KEY_VALUE_MASK) | GTK_PLANE)
}

/// The Flutter logical key for a key's unmodified keysym. Unmapped keysyms
/// keep their raw value; a key without any keysym gets the GTK-plane id of
/// keysym 0 rather than 0, which Flutter reserves for "no key".
pub(crate) fn flutter_logical_key(raw_keysym: Option<Keysym>) -> u64 {
    let raw = raw_keysym.map_or(0, |keysym| keysym.raw() as u64);
    match key_mapping::GTK_KEYVAL_TO_LOGICAL_KEY_MAP.get(&raw) {
        Some(&key) => key,
        None if raw == 0 => GTK_PLANE,
        None => raw,
    }
}

#[derive(Default)]
pub struct SuperKeyForwarding {
    // Flutter sees these immediately; clients only see them once the shortcut is resolved.
    pending: Vec<VeshellKeyEvent>,
    consumed: HashMap<Keycode, VeshellKeyEvent>,
    forwarded: HashSet<Keycode>,
}

impl SuperKeyForwarding {
    fn resolve(
        &mut self,
        event: VeshellKeyEvent,
        handled: bool,
        held: &HashSet<Keycode>,
    ) -> Vec<VeshellKeyEvent> {
        if event.state == KeyState::Released {
            // The release settles a sequence whose presses are still withheld.
            if self
                .pending
                .iter()
                .any(|down| down.state == KeyState::Pressed && down.key_code == event.key_code)
            {
                if handled {
                    self.pending.clear();
                    return Vec::new();
                }
                let mut events = std::mem::take(&mut self.pending);
                for withheld in &events {
                    self.track_forwarded(*withheld);
                }
                self.track_forwarded(event);
                events.push(event);
                return events;
            }

            self.consume_pending();
            if self.forwarded.remove(&event.key_code) {
                self.consumed.remove(&event.key_code);
                return vec![event];
            }
            if self.consumed.remove(&event.key_code).is_some() {
                // A letter whose press was withheld keeps its release withheld
                // too. A modifier release must reach the client: while the
                // modifier was withheld, a newly focused client was handed the
                // compositor's modifier mask by keyboard enter, so it believes
                // the modifier is still pressed until this corrective release.
                if !Self::is_modifier(event.keysym) {
                    return Vec::new();
                }
            }
            // Untracked releases also reach the client: an unmatched modifier
            // release is toolkit noise, but the modifiers event that travels
            // with it unsticks a stale mask.
            self.track_forwarded(event);
            return vec![event];
        }

        if handled {
            self.consume_pending();
            if event.state == KeyState::Pressed {
                self.consumed.insert(event.key_code, event);
            }
            return Vec::new();
        }

        let is_super = matches!(event.keysym, Keysym::Super_L | Keysym::Super_R);
        if self.pending.is_empty() {
            if is_super && event.state == KeyState::Pressed {
                self.pending.push(event);
                return Vec::new();
            }
            if event.state == KeyState::Pressed && !Self::is_modifier(event.keysym) {
                // Only replay withheld modifiers the client could still believe
                // are held: physically released ones never appear in a fresh
                // keyboard enter, so replaying their press would stick them.
                let mut modifiers: Vec<_> = self
                    .consumed
                    .values()
                    .copied()
                    .filter(|down| Self::is_modifier(down.keysym) && held.contains(&down.key_code))
                    .collect();
                modifiers.sort_by_key(|down| down.time.micros());
                if !modifiers.is_empty() {
                    for down in &modifiers {
                        self.consumed.remove(&down.key_code);
                        self.track_forwarded(*down);
                    }
                    self.track_forwarded(event);
                    modifiers.push(event);
                    return modifiers;
                }
            }
            self.track_forwarded(event);
            return vec![event];
        }

        self.pending.push(event);
        if Self::is_modifier(event.keysym) {
            return Vec::new();
        }

        let events = std::mem::take(&mut self.pending);
        for event in &events {
            self.track_forwarded(*event);
        }
        events
    }

    fn is_modifier(keysym: Keysym) -> bool {
        matches!(
            keysym,
            Keysym::Super_L
                | Keysym::Super_R
                | Keysym::Shift_L
                | Keysym::Shift_R
                | Keysym::Control_L
                | Keysym::Control_R
                | Keysym::Alt_L
                | Keysym::Alt_R
                | Keysym::Meta_L
                | Keysym::Meta_R
                | Keysym::ISO_Level3_Shift
        )
    }

    pub(crate) fn clear(&mut self) {
        self.pending.clear();
        self.consumed.clear();
        self.forwarded.clear();
    }

    fn consume_pending(&mut self) {
        for event in self.pending.drain(..) {
            match event.state {
                KeyState::Pressed => {
                    self.consumed.insert(event.key_code, event);
                }
                KeyState::Released => {
                    self.consumed.remove(&event.key_code);
                }
            }
        }
    }

    fn track_forwarded(&mut self, event: VeshellKeyEvent) {
        match event.state {
            KeyState::Pressed => {
                self.forwarded.insert(event.key_code);
            }
            KeyState::Released => {
                self.forwarded.remove(&event.key_code);
            }
        }
    }
}

/// The synthetic events that tell Flutter a lock key is already active.
///
/// Flutter keeps NumLock in its own lock-mode set, toggling it on each NumLock
/// key event. A lock that was enabled before the shell started was never seen,
/// so Flutter would treat numpad 4/6 as arrow keys. The pair presses and
/// releases NumLock so Flutter's state matches the compositor's.
fn num_lock_sync_events(mods: ModifiersState) -> [VeshellKeyEvent; 2] {
    let pressed = VeshellKeyEvent {
        // XKB keycode for Num Lock (Linux `KEY_NUMLOCK` + 8).
        key_code: Keycode::new(0x4d),
        raw_keysym: Some(Keysym::Num_Lock),
        keysym: Keysym::Num_Lock,
        state: KeyState::Pressed,
        time: InputTime::from_micros(0),
        mods,
        mods_changed: false,
        synthesized: true,
    };
    [
        pressed,
        VeshellKeyEvent {
            state: KeyState::Released,
            ..pressed
        },
    ]
}

/// Keeps Flutter's inferred NumLock state in step with the compositor.
///
/// Flutter starts with all lock modes disabled. It only toggles NumLock on a
/// NumLock key event, so a lock that was already on at startup (or a toggle
/// Flutter never received) leaves it out of sync. Send a synthetic tap to flip
/// it back, like Flutter's GTK embedder does for its lock records.
fn sync_flutter_lock_modes<BackendData: Backend + 'static>(data: &mut State<BackendData>) {
    if data.flutter_engine.is_none() {
        return;
    }
    let mods = data.keyboard.modifier_state();
    if data.flutter_num_lock == mods.num_lock {
        return;
    }
    let [pressed, released] = num_lock_sync_events(mods);
    let engine = data.flutter_engine.as_mut().unwrap();
    for event in [pressed, released] {
        if let Err(err) = engine.send_key_event(event, false, false) {
            error!(?err, "Failed to sync Flutter NumLock");
        }
    }
    data.flutter_num_lock = mods.num_lock;
}

/// Trades the key chosen as Super (`keyboard.superKey`) with the left Super
/// key, before the keymap sees either: the chosen key then produces Super, and
/// the left Super key takes over the chosen key's role (AltGr for Right Alt).
/// Every keyboard has a left Super key, so nothing is lost.
///
/// A swap is its own inverse: applying it to the keycodes Smithay holds gives
/// back the device's (see `State::release_all_keys`). It is off while a game
/// runs, which gets its keys as the device sends them.
pub fn swap_super_key<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    key_code: Keycode,
) -> Keycode {
    if data.meta_window_state.meta_window_in_gaming_mode.is_some() {
        return key_code;
    }
    swap_super_key_code(data.super_key, key_code)
}

/// The keycode `key_code` is read as once `super_key` traded places with the
/// left Super key.
pub(crate) fn swap_super_key_code(super_key: SuperKey, key_code: Keycode) -> Keycode {
    let Some(chosen) = super_key_linux_code(super_key) else {
        return key_code;
    };
    let left_super = input_linux::sys::KEY_LEFTMETA as u32;
    let linux_code = key_code.raw() - 8;
    let swapped = if linux_code == left_super {
        chosen
    } else if linux_code == chosen {
        left_super
    } else {
        return key_code;
    };
    debug!("key {linux_code} acts as key {swapped}");
    Keycode::new(swapped + 8)
}

/// The Linux key code of the key chosen as Super, `None` for the left Super
/// key itself.
fn super_key_linux_code(super_key: SuperKey) -> Option<u32> {
    use input_linux::sys as keys;
    let code = match super_key {
        SuperKey::LeftSuper => return None,
        SuperKey::LeftAlt => keys::KEY_LEFTALT,
        SuperKey::RightAlt => keys::KEY_RIGHTALT,
        SuperKey::RightCtrl => keys::KEY_RIGHTCTRL,
        SuperKey::CapsLock => keys::KEY_CAPSLOCK,
        // The PC "Menu" key is `KEY_COMPOSE` (xkb `<MENU>`), not `KEY_MENU`.
        SuperKey::Menu => keys::KEY_COMPOSE,
    };
    Some(code as u32)
}

/// How long the next key waits for Flutter's answer to the one in flight.
///
/// Flutter answers in about a millisecond. Past this, the shell is stalled
/// (a long frame, a debugger pause): the queue moves on rather than freeze the
/// keyboard for every client too, and the late answer is still applied.
const FLUTTER_ANSWER_TIMEOUT: Duration = Duration::from_millis(300);

/// A hardware key event waiting for its turn in the [`KeyQueue`].
#[derive(Debug, Clone, Copy)]
struct QueuedKey {
    key_code: Keycode,
    state: KeyState,
    time: InputTime,
    synthesized: bool,
}

/// The key Flutter has to answer for before the next one is processed.
struct InFlightKey {
    key_code: Keycode,
    state: KeyState,
    /// Tells a stale timeout from the current key's.
    id: u64,
    timeout: Option<RegistrationToken>,
}

/// Hardware key events, processed one at a time through Flutter.
///
/// Processing a key updates the seat's keyboard state, and the key is only
/// forwarded to a client (or typed into a shell text field) once Flutter has
/// answered whether the shell handled it. Processing the next key before that
/// answer let the two drift apart: a forwarded key carried the modifiers of
/// later keys (an instant Ctrl+A reached a client as a plain A), and a shell
/// text field inserted a character after the framework had already applied a
/// later shortcut (a select-all collapsed by the letter typed before it).
/// Keys therefore wait here while one is in flight. See
/// `docs/specifications/keyboard.md`.
#[derive(Default)]
pub struct KeyQueue {
    waiting: VecDeque<QueuedKey>,
    in_flight: Option<InFlightKey>,
    next_id: u64,
}

/// Takes a hardware key event: processed now when no key is waiting for
/// Flutter's answer, else queued behind it.
pub fn handle_keyboard_event<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    key_code: Keycode,
    state: KeyState,
    time: InputTime,
    synthesized: bool,
) {
    data.key_queue.waiting.push_back(QueuedKey {
        key_code,
        state,
        time,
        synthesized,
    });
    pump_key_queue(data);
}

/// Processes queued keys until one has to wait for Flutter's answer.
fn pump_key_queue<BackendData: Backend + 'static>(data: &mut State<BackendData>) {
    while data.key_queue.in_flight.is_none() {
        let Some(key) = data.key_queue.waiting.pop_front() else {
            return;
        };
        let Some((key_code, state)) = process_key_event(data, key) else {
            continue;
        };
        let id = data.key_queue.next_id;
        data.key_queue.next_id += 1;
        let timeout = data
            .loop_handle
            .insert_source(
                Timer::from_duration(FLUTTER_ANSWER_TIMEOUT),
                move |_, _, data| {
                    if data
                        .key_queue
                        .in_flight
                        .as_ref()
                        .is_some_and(|key| key.id == id)
                    {
                        warn!("Flutter did not answer a key in time: processing the next ones");
                        data.key_queue.in_flight = None;
                        pump_key_queue(data);
                    }
                    TimeoutAction::Drop
                },
            )
            .ok();
        data.key_queue.in_flight = Some(InFlightKey {
            key_code,
            state,
            id,
            timeout,
        });
    }
}

/// Lets the next queued key through once Flutter's answer for the key in
/// flight has been applied.
fn complete_in_flight_key<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    key_code: Keycode,
    state: KeyState,
) {
    let is_in_flight = data
        .key_queue
        .in_flight
        .as_ref()
        .is_some_and(|key| key.key_code == key_code && key.state == state);
    if !is_in_flight {
        return;
    }
    if let Some(token) = data.key_queue.in_flight.take().and_then(|key| key.timeout) {
        data.loop_handle.remove(token);
    }
    pump_key_queue(data);
}

/// Routes one key event: the compositor's own hotkeys, gaming mode, or
/// Flutter. Returns the key Flutter now has to answer for, if any: its answer
/// ([`post_flutter_handle_key_event`]) lets the next queued key through.
fn process_key_event<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    key: QueuedKey,
) -> Option<(Keycode, KeyState)> {
    let QueuedKey {
        mut key_code,
        state,
        time,
        synthesized,
    } = key;
    // Flutter only learns about lock keys from their key events. Keep its
    // NumLock state in step with xkb before routing each event.
    sync_flutter_lock_modes(data);

    // Update the state of the keyboard.
    // Every key event must be passed through `glfw_key_codes.input_intercept`
    // so that Smithay knows what keys are pressed.
    let keyboard = data.keyboard.clone();
    key_code = swap_super_key(data, key_code);

    // 1. Update the Smithay keyboard state but intercept the event so it's not forwarded to the focused client just yet
    let Some(((mods, raw_keysym, keysym), mods_changed)) = keyboard.input_intercept::<_, _>(
        KeyboardSource::MAIN,
        data,
        key_code,
        state,
        |_, mods, keysym_handle| {
            // 2. Retrieve the keysym and modifiers with the xkb layout applied
            (
                *mods,
                keysym_handle.raw_latin_sym_or_raw_current_sym(),
                keysym_handle.modified_sym(),
            )
        },
    ) else {
        // Another source already holds (or released) this key: Smithay
        // absorbed the event, and it must go nowhere.
        return None;
    };

    // Never at a level kept by default: it would log what is typed,
    // passwords included.
    trace!(
        ?state,
        mods = ?mods,
        keysym = ::xkbcommon::xkb::keysym_get_name(keysym),
        "keysym",
    );

    let veshell_key_event = VeshellKeyEvent {
        key_code,
        raw_keysym,
        keysym,
        state,
        time,
        mods,
        mods_changed,
        synthesized,
    };

    // 3. Check if the keystroke result in compositor hotkeys shortcuts
    if handle_embedder_hotkeys(data, veshell_key_event) {
        data.super_key_forwarding.consume_pending();
        return None;
    }

    if data.gaming_input_active() {
        crate::input_method::forward_key(data, key_code, state, time, mods_changed);
        // Remember what the client was handed so the grab can hand it back:
        // leaving gaming mode must replay a release for every key still held.
        match state {
            KeyState::Pressed => {
                data.game_mode_forwarded_keys.insert(key_code);
            }
            KeyState::Released => {
                data.game_mode_forwarded_keys.remove(&key_code);
            }
        }
        return None;
    }

    // A key Flutter never received has no answer to wait for: drop it rather
    // than stall the queue behind it.
    if let Err(err) =
        data.flutter_engine
            .as_mut()
            .unwrap()
            .send_key_event(veshell_key_event, false, true)
    {
        error!(
            ?err,
            key_code = key_code.raw(),
            "Failed to send key event to Flutter"
        );
        return None;
    }
    // The framework toggles NumLock on the NumLock key's down event, matching
    // the post-event xkb state; keep our mirror of Flutter's state current.
    data.flutter_num_lock = veshell_key_event.mods.num_lock;

    // Track what Flutter believes is held: every press is remembered and
    // its release retires it. The capture-session branch replays a
    // swallowed release whose press already arrived here so the pairing
    // survives a selection that starts with a modifier held.
    match veshell_key_event.state {
        KeyState::Pressed => {
            data.flutter_sent_keys.insert(key_code, veshell_key_event);
        }
        KeyState::Released => {
            data.flutter_sent_keys.remove(&key_code);
        }
    }

    // Initiate key repeat.
    // The callback that gets called repeatedly is defined in the constructor of `State`.
    // Modifier keys do nothing on their own, so it doesn't make sense to repeat them.
    // TODO: It would be nice to be able to define the callback here next to this block of code
    // because asynchronous flows like this one are difficult to follow.
    if !mods_changed {
        match state {
            KeyState::Pressed => {
                if let Some(interval) = repeat_interval(data.repeat_rate) {
                    data.key_repeater.down(
                        veshell_key_event,
                        Duration::from_millis(data.repeat_delay),
                        interval,
                    );
                }
            }
            KeyState::Released => {
                data.key_repeater.up(veshell_key_event);
            }
        }
    }

    Some((key_code, state))
}

/// Converts a repeat rate in characters per second into the timer interval used
/// by [`key_repeater::KeyRepeater`].
///
/// The rate is the same value advertised to clients through
/// `wl_keyboard.repeat_info`, where `0` means "repeating disabled". `None`
/// therefore disables the shell's own repeat as well.
pub(crate) fn repeat_interval(rate: u64) -> Option<Duration> {
    (rate > 0).then(|| Duration::from_millis((1000 / rate).max(1)))
}

/// Replays a release for every key the gaming-mode client still believes is held.
///
/// While gaming mode is active, [`handle_keyboard_event`] forwards key events
/// straight to the client instead of routing them through
/// [`SuperKeyForwarding`]. The chord that ends the mode (`Ctrl+Esc`) is consumed
/// by [`handle_embedder_hotkeys`], and the releases that follow it go back to
/// Flutter, so without this the client would keep the Ctrl of `Ctrl+Esc` — and
/// any other held key — down. The seat state is updated first so the modifiers
/// event that accompanies each release is correct.
pub(crate) fn release_game_mode_forwarded_keys<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
) {
    let keyboard = data.keyboard.clone();
    for key_code in std::mem::take(&mut data.game_mode_forwarded_keys) {
        let Some((_, mods_changed)) = keyboard.input_intercept(
            KeyboardSource::MAIN,
            data,
            key_code,
            KeyState::Released,
            |_, _, _| (),
        ) else {
            continue;
        };
        crate::input_method::forward_key(
            data,
            key_code,
            KeyState::Released,
            InputTime::now(),
            mods_changed,
        );
    }
}

/// Clears the keys Flutter still believes are held when a client takes over.
///
/// Entering gaming mode routes key events to the client, so a key Flutter saw
/// pressed would never get its release. Replay the releases to Flutter and stop
/// any in-flight repeat first.
pub fn release_flutter_keys<BackendData: Backend + 'static>(data: &mut State<BackendData>) {
    data.key_repeater.stop();
    let released: Vec<VeshellKeyEvent> = data
        .flutter_sent_keys
        .drain()
        .map(|(_, mut event)| {
            event.state = KeyState::Released;
            event
        })
        .collect();
    let Some(engine) = data.flutter_engine.as_mut() else {
        return;
    };
    for event in released {
        if let Err(err) = engine.send_key_event(event, false, true) {
            error!(?err, "Failed to release a Flutter key");
        }
    }
}

fn handle_embedder_hotkeys<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    event: VeshellKeyEvent,
) -> bool {
    // Display brightness keys are hardware keys owned by the compositor. Driving
    // the panel here makes them work before the shell is focused and while the
    // screen is idle-dimmed, and keeps the brightness authority in one place.
    // The key is swallowed, so the configurable shell hotkeys never see the
    // function keys; bindings on other keys still work.
    if event.state == KeyState::Pressed {
        let step = match event.keysym {
            Keysym::XF86_MonBrightnessUp => Some(crate::brightness::BRIGHTNESS_STEP),
            Keysym::XF86_MonBrightnessDown => Some(-crate::brightness::BRIGHTNESS_STEP),
            _ => None,
        };
        if let Some(step) = step {
            data.brightness.adjust(step);
            data.notify_brightness_changed(crate::state::BrightnessChangeSource::Keys);
            return true;
        }
    }

    // The hardware power button is the compositor's too (logind leaves it to
    // us, see `idle::on_power_button`): it works while locked, in gaming mode
    // and before the shell is focused. Both edges are swallowed so no client
    // or shell hotkey ever sees half of it.
    if event.keysym == Keysym::XF86_PowerOff {
        if event.state == KeyState::Pressed {
            crate::idle::on_power_button(data);
        }
        return true;
    }

    // While locked, only the keys that cannot reveal or reach the session
    // stay live: brightness (above), VT switching and the compositor exit.
    // Capture and the gaming-mode toggle are swallowed; everything else goes
    // to the lock screen in Flutter.
    if data.is_locked() {
        if (Keysym::XF86_Switch_VT_1.raw()..=Keysym::XF86_Switch_VT_12.raw())
            .contains(&event.keysym.raw())
        {
            let vt = (event.keysym.raw() - Keysym::XF86_Switch_VT_1.raw() + 1) as i32;
            BackendData::switch_vt(data, vt);
            return true;
        }
        if event.keysym == Keysym::Delete && event.mods.alt && event.mods.logo {
            data.running.store(false, Ordering::SeqCst);
            return true;
        }
        return event.keysym == Keysym::Print;
    }

    // While a recording runs, the desktop stays live and input flows
    // normally; Print is the only finisher the user controls (Escape and
    // clicks are never a stop action). The recording also finalizes on
    // layout changes from its pump.
    if data.capture_state.recording_session.is_some() {
        if event.state == KeyState::Pressed && event.keysym == Keysym::Print {
            crate::capture::stop_recording(data, "user stop");
        }
        return false;
    }

    // While a screenshot session runs, the desktop must stay frozen: keys
    // are swallowed and never forwarded to a client. One exception keeps
    // the Flutter key state consistent: a release for a press that was
    // already sent to Flutter gets its matching keyup synthesized too,
    // otherwise Flutter keeps believing that key is held (which froze the
    // shell hotkeys after selection sessions).
    if data.capture_state.session.is_some() {
        if event.state == KeyState::Released
            && data.flutter_sent_keys.remove(&event.key_code).is_some()
        {
            if let Err(err) = data
                .flutter_engine
                .as_mut()
                .unwrap()
                .send_key_event(event, false, true)
            {
                error!(?err, "Failed to send pending key release to Flutter");
            }
        }
        if event.keysym == Keysym::Escape && event.state == KeyState::Pressed {
            crate::capture::cancel_capture_session(data);
        }
        return true;
    }

    // Capture the exact rendering state at the moment the hotkey is
    // pressed: Rust owns the whole flow, the key never reaches Flutter.
    // Shift+Print records the dragged area live; plain Print takes a
    // screenshot.
    if event.keysym == Keysym::Print && event.state == KeyState::Pressed {
        let pointer_location = data.pointer.current_location();
        crate::capture::begin_capture_session(data, pointer_location, event.mods.shift);
        return true;
    }

    // Switching to another VT
    if (Keysym::XF86_Switch_VT_1.raw()..=Keysym::XF86_Switch_VT_12.raw())
        .contains(&event.keysym.raw())
    {
        let vt = (event.keysym.raw() - Keysym::XF86_Switch_VT_1.raw() + 1) as i32;
        BackendData::switch_vt(data, vt);
        return true;
    }

    // Exiting the compositor (Meta+Alt+Delete; deliberately awkward so it is
    // not hit by accident).
    if event.keysym == Keysym::Delete && event.mods.alt && event.mods.logo {
        data.running.store(false, Ordering::SeqCst);
        return true;
    }

    // disable gaming mode
    if event.keysym == Keysym::Escape && event.mods.ctrl {
        leave_gaming_mode(data);
        return true;
    }

    false
}

/// Ends gaming mode, if a window is in it: the exit shared by `Ctrl+Esc` and
/// the gamepad's held Guide button.
pub fn leave_gaming_mode<BackendData: Backend + 'static>(data: &mut State<BackendData>) {
    let Some(meta_window_id) = data.meta_window_state.meta_window_in_gaming_mode.clone() else {
        return;
    };
    // The client only ever saw the presses of keys forwarded while gaming:
    // release them now, before the mode is torn down, or it keeps them held
    // (the Ctrl of `Ctrl+Esc` among them).
    release_game_mode_forwarded_keys(data);
    data.patch_meta_window(
        crate::meta_window_state::meta_window::MetaWindowPatch::UpdateGameModeActivated {
            id: meta_window_id,
            value: false,
        },
        true,
    );
}

/// What takes the keys the shell leaves while the shell owns the keyboard,
/// instead of the focused Wayland client.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum KeySink {
    /// A shell text field, through the text input.
    TextInput,
    /// A native Terminal, repeats included (the shell repeats keys for it, as
    /// for itself).
    Terminal,
}

/// The sink of the keys the shell leaves, if the shell owns the keyboard.
fn key_sink<BackendData: Backend + 'static>(data: &State<BackendData>) -> Option<KeySink> {
    if data
        .flutter_engine
        .as_ref()
        .is_some_and(|engine| engine.text_input.is_active())
    {
        Some(KeySink::TextInput)
    } else if data.terminals.is_focused() {
        Some(KeySink::Terminal)
    } else {
        None
    }
}

/// Types a key the shell left into [sink].
fn feed_key_sink<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    sink: KeySink,
    event: &VeshellKeyEvent,
) {
    match sink {
        KeySink::TextInput => {
            if event.state == KeyState::Pressed && !event.mods.ctrl && !event.mods.alt {
                let text_input = &mut data.flutter_engine.as_mut().unwrap().text_input;
                text_input.press_key(event.keysym);
            }
        }
        KeySink::Terminal => crate::terminal::key(data, event),
    }
}

/// Applies Flutter's answer for a key, then lets the next queued key through.
pub fn post_flutter_handle_key_event<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    event: VeshellKeyEvent,
    handled: bool,
    repeat: bool,
) {
    apply_flutter_answer(data, event, handled, repeat);
    // A repeat feeds the shell only and is never queued.
    if !repeat {
        complete_in_flight_key(data, event.key_code, event.state);
    }
}

fn apply_flutter_answer<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    event: VeshellKeyEvent,
    handled: bool,
    repeat: bool,
) {
    // The lock screen is the only key consumer while locked: nothing is ever
    // forwarded to a client, whatever Flutter did with the key, and only its
    // text field takes what the shell left.
    let sink = key_sink(data);
    if data.is_locked() {
        data.super_key_forwarding.clear();
        if sink == Some(KeySink::TextInput) && !handled {
            feed_key_sink(data, KeySink::TextInput, &event);
        }
        return;
    }

    // The shell owns the keyboard: whether the key was handled or not, it
    // never reaches the Wayland client.
    if let Some(sink) = sink {
        data.super_key_forwarding.clear();
        if !handled {
            feed_key_sink(data, sink, &event);
        }
        return;
    }

    // Auto-repeat exists only to feed the Flutter shell, which (unlike Wayland
    // clients) does not repeat keys on its own. Wayland hands repetition to the
    // client through `wl_keyboard.repeat_info`, so forwarding these synthesized
    // repeats would double every held key in the focused client. Repeats never
    // mutate the forwarding state either: they are not key transitions.
    if repeat {
        return;
    }

    // Replay an unhandled prefix before its chord key, or drop a handled sequence.
    let keyboard = data.keyboard.clone();
    let held = keyboard.pressed_keys();
    for client_event in data.super_key_forwarding.resolve(event, handled, &held) {
        // A password field's keys never go through the input method.
        crate::input_method::forward_key(
            data,
            client_event.key_code,
            client_event.state,
            client_event.time,
            client_event.mods_changed,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(key_code: u32, keysym: Keysym, state: KeyState) -> VeshellKeyEvent {
        VeshellKeyEvent {
            key_code: Keycode::new(key_code),
            raw_keysym: Some(keysym),
            keysym,
            state,
            time: InputTime::from_micros(0),
            mods: ModifiersState::default(),
            mods_changed: false,
            synthesized: false,
        }
    }

    fn held(keys: &[u32]) -> HashSet<Keycode> {
        keys.iter().map(|code| Keycode::new(*code)).collect()
    }

    /// The keycode a device key (Linux code) is read as with `super_key`.
    fn read_as(super_key: SuperKey, linux_code: u32) -> u32 {
        swap_super_key_code(super_key, Keycode::new(linux_code + 8)).raw() - 8
    }

    #[test]
    fn the_chosen_super_key_trades_places_with_left_super() {
        use input_linux::sys as keys;
        let left_super = keys::KEY_LEFTMETA as u32;
        for (super_key, chosen) in [
            (SuperKey::LeftAlt, keys::KEY_LEFTALT),
            (SuperKey::RightAlt, keys::KEY_RIGHTALT),
            (SuperKey::RightCtrl, keys::KEY_RIGHTCTRL),
            (SuperKey::CapsLock, keys::KEY_CAPSLOCK),
            (SuperKey::Menu, keys::KEY_COMPOSE),
        ] {
            assert_eq!(
                read_as(super_key, chosen as u32),
                left_super,
                "{super_key:?}"
            );
            assert_eq!(
                read_as(super_key, keys::KEY_LEFTMETA as u32),
                chosen as u32,
                "{super_key:?}"
            );
            // The right Super key and every other key are left alone.
            assert_eq!(
                read_as(super_key, keys::KEY_RIGHTMETA as u32),
                keys::KEY_RIGHTMETA as u32
            );
            assert_eq!(read_as(super_key, keys::KEY_A as u32), keys::KEY_A as u32);
            // A swap is its own inverse (`State::release_all_keys`).
            let once = swap_super_key_code(super_key, Keycode::new(chosen as u32 + 8));
            assert_eq!(
                swap_super_key_code(super_key, once).raw() - 8,
                chosen as u32
            );
        }
    }

    #[test]
    fn left_super_swaps_nothing() {
        use input_linux::sys as keys;
        for code in [keys::KEY_LEFTMETA, keys::KEY_LEFTALT, keys::KEY_RIGHTALT] {
            assert_eq!(read_as(SuperKey::LeftSuper, code as u32), code as u32);
        }
    }

    #[test]
    fn num_lock_sync_events_match_the_key_mapping() {
        let mods = ModifiersState {
            num_lock: true,
            ..Default::default()
        };
        let [pressed, released] = num_lock_sync_events(mods);

        assert_eq!(pressed.key_code, Keycode::new(0x4d));
        assert_eq!(pressed.raw_keysym, Some(Keysym::Num_Lock));
        assert_eq!(pressed.keysym, Keysym::Num_Lock);
        assert_eq!(pressed.state, KeyState::Pressed);
        assert!(pressed.synthesized);
        assert!(pressed.mods.num_lock);
        assert_eq!(released.state, KeyState::Released);
        assert_eq!(released.key_code, pressed.key_code);

        assert_eq!(
            key_mapping::XKB_TO_PHYSICAL_KEY_MAP.get(&(pressed.key_code.raw() as u64)),
            Some(&0x00070053),
            "the synthetic keycode must resolve to the physical NumLock key",
        );
        assert_eq!(
            key_mapping::GTK_KEYVAL_TO_LOGICAL_KEY_MAP.get(&(Keysym::Num_Lock.raw() as u64)),
            Some(&0x0010000010a),
            "Num_Lock must resolve to Flutter's numLock logical key",
        );
    }

    #[test]
    fn unmapped_keys_get_gtk_plane_ids() {
        // Keycodes 208 (a headset's play/pause) and 248 (a convertible's
        // hinge switch) are not in the generated map; they once panicked.
        for code in [208, 248] {
            assert_eq!(
                key_mapping::XKB_TO_PHYSICAL_KEY_MAP.get(&code),
                None,
                "{code} should be unmapped for this test to mean anything",
            );
            assert_eq!(
                flutter_physical_key(Keycode::new(code as u32)),
                0x01500000000 | code,
            );
        }
        // A mapped keycode keeps its mapping.
        assert_eq!(flutter_physical_key(Keycode::new(0x4d)), 0x00070053);
    }

    #[test]
    fn logical_key_is_never_zero() {
        assert_eq!(flutter_logical_key(None), 0x01500000000);
        assert_eq!(flutter_logical_key(Some(Keysym::NoSymbol)), 0x01500000000);
        assert_eq!(flutter_logical_key(Some(Keysym::Num_Lock)), 0x0010000010a);
        // Unmapped keysyms keep their raw value.
        assert_eq!(flutter_logical_key(Some(Keysym::a)), 0x61);
    }

    #[test]
    fn repeat_interval_maps_rate_to_milliseconds() {
        // A rate of 0 disables repeating entirely, mirroring `repeat_info`.
        assert_eq!(repeat_interval(0), None);
        // 30 chars/s -> 33 ms between repeats.
        assert_eq!(repeat_interval(30), Some(Duration::from_millis(33)));
        assert_eq!(repeat_interval(25), Some(Duration::from_millis(40)));
        // A pathologically high rate still yields a non-zero interval.
        assert_eq!(repeat_interval(5000), Some(Duration::from_millis(1)));
    }

    #[test]
    fn overview_tap_never_reaches_client() {
        let mut forwarding = SuperKeyForwarding::default();
        let down = key(133, Keysym::Super_L, KeyState::Pressed);
        let up = key(133, Keysym::Super_L, KeyState::Released);
        assert!(forwarding.resolve(down, false, &held(&[])).is_empty());
        assert!(forwarding.resolve(up, true, &held(&[133])).is_empty());
        assert!(forwarding.pending.is_empty());
    }

    #[test]
    fn unhandled_super_chord_forwards_modifier_first() {
        let mut forwarding = SuperKeyForwarding::default();
        let down = key(133, Keysym::Super_L, KeyState::Pressed);
        let up = key(133, Keysym::Super_L, KeyState::Released);
        let chord = key(38, Keysym::a, KeyState::Pressed);
        assert!(forwarding.resolve(down, false, &held(&[133])).is_empty());
        let events = forwarding.resolve(chord, false, &held(&[133, 38]));
        assert_eq!(events.len(), 2);
        assert_eq!(events[0].key_code, down.key_code);
        assert_eq!(events[1].key_code, chord.key_code);
        assert_eq!(forwarding.resolve(up, false, &held(&[133])).len(), 1);
    }

    #[test]
    fn configured_super_chords_suppress_letters_and_correct_modifiers() {
        for (code, symbol) in [
            (25, Keysym::w),
            (39, Keysym::s),
            (40, Keysym::d),
            (38, Keysym::a),
            (24, Keysym::q),
        ] {
            let mut forwarding = SuperKeyForwarding::default();
            let super_down = key(133, Keysym::Super_L, KeyState::Pressed);
            let super_up = key(133, Keysym::Super_L, KeyState::Released);
            let chord_down = key(code, symbol, KeyState::Pressed);
            let chord_up = key(code, symbol, KeyState::Released);
            assert!(forwarding
                .resolve(super_down, false, &held(&[133]))
                .is_empty());
            assert!(forwarding
                .resolve(chord_down, true, &held(&[133, code]))
                .is_empty());
            // The letter release stays withheld with its press.
            assert!(forwarding
                .resolve(chord_up, false, &held(&[133]))
                .is_empty());
            // The modifier release corrects the mask a focused client could have
            // received from keyboard enter during the chord.
            assert_eq!(forwarding.resolve(super_up, false, &held(&[])).len(), 1);
            assert!(forwarding.consumed.is_empty());
        }
    }

    #[test]
    fn unhandled_super_tap_forwards_both_events() {
        let mut forwarding = SuperKeyForwarding::default();
        let down = key(133, Keysym::Super_L, KeyState::Pressed);
        let up = key(133, Keysym::Super_L, KeyState::Released);
        assert!(forwarding.resolve(down, false, &held(&[133])).is_empty());
        let events = forwarding.resolve(up, false, &held(&[]));
        assert_eq!(events.len(), 2);
        assert_eq!(events[0].state, KeyState::Pressed);
        assert_eq!(events[1].state, KeyState::Released);
    }

    #[test]
    fn consumed_modifier_press_release_corrects_client_mask() {
        let mut forwarding = SuperKeyForwarding::default();
        let down = key(133, Keysym::Super_L, KeyState::Pressed);
        let up = key(133, Keysym::Super_L, KeyState::Released);
        assert!(forwarding.resolve(down, true, &held(&[133])).is_empty());
        assert_eq!(forwarding.resolve(up, false, &held(&[])).len(), 1);
    }

    #[test]
    fn shifted_host_chord_suppresses_letters_and_corrects_modifiers() {
        let mut forwarding = SuperKeyForwarding::default();
        let super_down = key(133, Keysym::Super_L, KeyState::Pressed);
        let shift_down = key(50, Keysym::Shift_L, KeyState::Pressed);
        let chord_down = key(25, Keysym::w, KeyState::Pressed);
        assert!(forwarding
            .resolve(super_down, false, &held(&[133]))
            .is_empty());
        assert!(forwarding
            .resolve(shift_down, false, &held(&[133, 50]))
            .is_empty());
        assert!(forwarding
            .resolve(chord_down, true, &held(&[133, 50, 25]))
            .is_empty());
        // The letter release stays withheld, modifier releases do not.
        assert!(forwarding
            .resolve(
                key(25, Keysym::w, KeyState::Released),
                false,
                &held(&[133, 50])
            )
            .is_empty());
        assert_eq!(
            forwarding
                .resolve(
                    key(50, Keysym::Shift_L, KeyState::Released),
                    false,
                    &held(&[133])
                )
                .len(),
            1
        );
        assert_eq!(
            forwarding
                .resolve(
                    key(133, Keysym::Super_L, KeyState::Released),
                    false,
                    &held(&[])
                )
                .len(),
            1
        );
        assert!(forwarding.consumed.is_empty());
    }

    #[test]
    fn unhandled_shifted_chord_replays_prefix_in_order() {
        let mut forwarding = SuperKeyForwarding::default();
        let super_down = key(133, Keysym::Super_L, KeyState::Pressed);
        let shift_down = key(50, Keysym::Shift_L, KeyState::Pressed);
        let chord_down = key(25, Keysym::w, KeyState::Pressed);
        assert!(forwarding
            .resolve(super_down, false, &held(&[133]))
            .is_empty());
        assert!(forwarding
            .resolve(shift_down, false, &held(&[133, 50]))
            .is_empty());
        let events = forwarding.resolve(chord_down, false, &held(&[133, 50, 25]));
        assert_eq!(events.len(), 3);
        assert_eq!(events[0].key_code, super_down.key_code);
        assert_eq!(events[1].key_code, shift_down.key_code);
        assert_eq!(events[2].key_code, chord_down.key_code);
        assert_eq!(
            forwarding
                .resolve(
                    key(50, Keysym::Shift_L, KeyState::Released),
                    true,
                    &held(&[133])
                )
                .len(),
            1
        );
    }

    #[test]
    fn later_unhandled_chord_replays_held_super_after_host_shortcut() {
        let mut forwarding = SuperKeyForwarding::default();
        let super_down = key(133, Keysym::Super_L, KeyState::Pressed);
        let host_down = key(25, Keysym::w, KeyState::Pressed);
        let client_down = key(52, Keysym::z, KeyState::Pressed);
        forwarding.resolve(super_down, false, &held(&[133]));
        forwarding.resolve(host_down, true, &held(&[133, 25]));
        assert!(forwarding
            .resolve(key(25, Keysym::w, KeyState::Released), false, &held(&[133]))
            .is_empty());
        let events = forwarding.resolve(client_down, false, &held(&[133, 52]));
        assert_eq!(events.len(), 2);
        assert_eq!(events[0].key_code, super_down.key_code);
        assert_eq!(events[1].key_code, client_down.key_code);
        assert_eq!(
            forwarding
                .resolve(
                    key(133, Keysym::Super_L, KeyState::Released),
                    false,
                    &held(&[])
                )
                .len(),
            1
        );
    }

    #[test]
    fn consumed_map_entry_needs_physical_hold_to_replay() {
        let mut forwarding = SuperKeyForwarding::default();
        let down = key(133, Keysym::Super_L, KeyState::Pressed);
        forwarding.consumed.insert(down.key_code, down);
        // Super is no longer physically held, so the phantom press stays hidden.
        let events = forwarding.resolve(key(52, Keysym::z, KeyState::Pressed), false, &held(&[52]));
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].key_code, Keycode::new(52));
    }
}
