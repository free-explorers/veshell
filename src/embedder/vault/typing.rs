//! A login typed into another application's window (see
//! `docs/specifications/password_managers.md`): the user name, Tab, then the
//! password. Enter is never pressed.
//!
//! Into a field that speaks `zwp_text_input_v3` (see `crate::text_input`),
//! the text is committed whole: a password field gets the password alone,
//! another the user name, then Tab, and the password goes to the field Tab
//! leads to. Elsewhere, it is typed as key presses.
//!
//! The presses come from a keyboard source of their own and go to the window
//! they were chosen for alone: they wait for it to have the keyboard, and stop
//! if it loses it, if the session locks or if the user presses a key.

use std::cell::RefCell;
use std::collections::{HashSet, VecDeque};
use std::rc::Rc;
use std::time::{Duration, Instant};

use smithay::backend::input::{InputTime, KeyState};
use smithay::input::keyboard::{xkb, KeyboardSource, Keycode, Keysym};
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::wayland_server::protocol::wl_surface::WlSurface;
use smithay::utils::SERIAL_COUNTER;
use smithay::wayland::seat::WaylandFocus;
use smithay::wayland::text_input::TextInputSeat;
use zeroize::Zeroizing;

use super::contract::Secret;
use crate::backend::Backend;
use crate::state::State;

/// The time between two key events.
const PACE: Duration = Duration::from_millis(5);

/// How long the window may take to get the keyboard back, and the user to
/// release the keys that chose the account.
const WAIT: Duration = Duration::from_secs(1);

/// How long a client that speaks text-input may take to activate its field
/// again once its window has the keyboard back.
const FIELD_WAIT: Duration = Duration::from_millis(200);

/// Marks a press among the key events, a release otherwise.
const PRESSED: u32 = 1 << 31;

/// Why the presses stopped before the end.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stopped {
    /// A character no key of the layout types (one of a dead key, a control
    /// character).
    NotTypeable,
    /// The window lost the keyboard, or never got it back.
    FocusLeft,
    /// The user pressed a key meanwhile.
    Interrupted,
    SessionLocked,
}

impl Stopped {
    /// Its name for the shell.
    pub fn code(self) -> &'static str {
        match self {
            Self::NotTypeable => "not_typeable",
            Self::FocusLeft => "focus_left",
            Self::Interrupted => "interrupted",
            Self::SessionLocked => "session_locked",
        }
    }
}

/// A step of a login typed into a window.
enum Action {
    /// Key events: a keycode, with [PRESSED] for a press.
    Keys(Zeroizing<Vec<u32>>),
    /// Text committed whole to the window's field.
    Commit(Zeroizing<String>),
    /// The text for the field Tab leads to, a field activated after the one
    /// numbered [after]: committed to it, or typed if none comes.
    NextField { after: u64, text: Zeroizing<String> },
}

/// The field of the window that has the keyboard, as [plan] needs it: whether
/// it takes a password, and its activation.
#[derive(Debug, Clone, Copy)]
pub struct Field {
    pub is_secret: bool,
    pub activation: u64,
}

/// The steps typing [user_name] and [password] into a window whose field
/// with the keyboard is [field]; [keys] makes the key events of a text, and
/// of Tab with it.
fn plan(
    field: Option<Field>,
    user_name: &str,
    password: Option<&str>,
    mut keys: impl FnMut(&str, Option<&str>) -> Result<Zeroizing<Vec<u32>>, Stopped>,
) -> Result<VecDeque<Action>, Stopped> {
    let text = |text: &str| Zeroizing::new(text.to_owned());
    Ok(match (field, password) {
        (None, _) => VecDeque::from([Action::Keys(keys(user_name, password)?)]),
        // A password field: its password, or the user name the vault gave
        // alone.
        (
            Some(Field {
                is_secret: true, ..
            }),
            _,
        ) => VecDeque::from([Action::Commit(text(password.unwrap_or(user_name)))]),
        (Some(_), None) => VecDeque::from([Action::Commit(text(user_name))]),
        (Some(Field { activation, .. }), Some(password)) => VecDeque::from([
            Action::Commit(text(user_name)),
            // Tab alone.
            Action::Keys(keys("", Some(""))?),
            Action::NextField {
                after: activation,
                text: text(password),
            },
        ]),
    })
}

/// What a login typed into a window is.
pub struct Typing {
    source: KeyboardSource,
    surface: WlSurface,
    user_name: Secret,
    /// None when only the user name is typed.
    password: Option<Secret>,
    /// The steps, made once the window has the keyboard.
    actions: VecDeque<Action>,
    /// The next key event of the first step's.
    next: usize,
    held: HashSet<u32>,
    /// Since the window was waited for, or the last step ended.
    since: Instant,
    /// Since the window has the keyboard back.
    focused: Option<Instant>,
    started: bool,
}

impl Typing {
    pub fn new(surface: WlSurface, user_name: Secret, password: Option<Secret>) -> Self {
        Self {
            source: KeyboardSource::new_auxiliary(),
            surface,
            user_name,
            password,
            actions: VecDeque::new(),
            next: 0,
            held: HashSet::new(),
            since: Instant::now(),
            focused: None,
            started: false,
        }
    }
}

/// The modifier keys of the layout, and Tab.
struct Keys {
    shift: Option<u32>,
    level3: Option<u32>,
    tab: Option<u32>,
}

/// Each way of holding the modifiers, in the order they are tried: the
/// fewest first.
const HOLDS: [(bool, bool); 4] = [(false, false), (true, false), (false, true), (true, true)];

/// The key events that type [user_name], Tab and [password] into a client
/// whose keyboard is [keymap] in [state], or the character that cannot be.
pub fn key_events(
    keymap: &xkb::Keymap,
    state: &xkb::State,
    user_name: &str,
    password: Option<&str>,
) -> Result<Zeroizing<Vec<u32>>, Stopped> {
    let layout = state.serialize_layout(xkb::STATE_LAYOUT_EFFECTIVE);
    let locked = state.serialize_mods(xkb::STATE_MODS_LOCKED);
    let keys = Keys {
        shift: key_of(keymap, layout, Keysym::Shift_L)
            .or_else(|| key_of(keymap, layout, Keysym::Shift_R)),
        level3: key_of(keymap, layout, Keysym::ISO_Level3_Shift),
        tab: key_of(keymap, layout, Keysym::Tab),
    };
    // The state each hold leaves the keyboard in.
    let held: Vec<Option<xkb::State>> = HOLDS
        .iter()
        .map(|&(shift, level3)| {
            let mut held = xkb::State::new(keymap);
            held.update_mask(0, 0, locked, 0, 0, layout);
            for (wanted, key) in [(shift, keys.shift), (level3, keys.level3)] {
                if wanted {
                    held.update_key(Keycode::new(key?), xkb::KeyDirection::Down);
                }
            }
            Some(held)
        })
        .collect();
    let mut events = Zeroizing::new(Vec::new());
    let type_text = |text: &str, events: &mut Vec<u32>| -> Result<(), Stopped> {
        for character in text.chars() {
            let (hold, key) = stroke(keymap, &held, character).ok_or(Stopped::NotTypeable)?;
            let (shift, level3) = HOLDS[hold];
            let modifiers: Vec<u32> = [(shift, keys.shift), (level3, keys.level3)]
                .into_iter()
                .filter_map(|(wanted, key)| wanted.then_some(key).flatten())
                .collect();
            press(events, &modifiers, key);
        }
        Ok(())
    };
    type_text(user_name, &mut events)?;
    if let Some(password) = password {
        press(&mut events, &[], keys.tab.ok_or(Stopped::NotTypeable)?);
        type_text(password, &mut events)?;
    }
    Ok(events)
}

/// Presses [key] with [modifiers] held.
fn press(events: &mut Vec<u32>, modifiers: &[u32], key: u32) {
    events.extend(modifiers.iter().map(|modifier| modifier | PRESSED));
    events.extend([key | PRESSED, key]);
    events.extend(modifiers.iter().rev());
}

/// The key that types [character], and the index of the hold it needs.
fn stroke(
    keymap: &xkb::Keymap,
    held: &[Option<xkb::State>],
    character: char,
) -> Option<(usize, u32)> {
    // Control characters would be Enter, Tab, Escape.
    if character.is_control() {
        return None;
    }
    let keys = keymap.min_keycode().raw()..=keymap.max_keycode().raw();
    held.iter().enumerate().find_map(|(hold, state)| {
        let state = state.as_ref()?;
        keys.clone().find_map(|key| {
            let keycode = Keycode::new(key);
            // The keypad's keys mean something else to some applications.
            let is_keypad = (Keysym::KP_Space.raw()..=Keysym::KP_Equal.raw())
                .contains(&state.key_get_one_sym(keycode).raw());
            (!is_keypad && state.key_get_utf32(keycode) == character as u32).then_some((hold, key))
        })
    })
}

/// The key typing [keysym] without any modifier in [layout].
fn key_of(keymap: &xkb::Keymap, layout: u32, keysym: Keysym) -> Option<u32> {
    (keymap.min_keycode().raw()..=keymap.max_keycode().raw()).find(|&key| {
        keymap
            .key_get_syms_by_level(Keycode::new(key), layout, 0)
            .contains(&keysym)
    })
}

/// Starts typing: [done] is told how it ended.
pub fn start<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    typing: Typing,
    done: impl FnOnce(&mut State<BackendData>, Result<(), Stopped>) + 'static,
) {
    let done = Rc::new(RefCell::new(Some(done)));
    let mut typing = Some(typing);
    let end = done.clone();
    let started = state
        .loop_handle
        .insert_source(Timer::immediate(), move |_, _, state| {
            let Some(current) = typing.as_mut() else {
                return TimeoutAction::Drop;
            };
            let Some(result) = step(state, current) else {
                return TimeoutAction::ToDuration(PACE);
            };
            if result.is_err() {
                let source = current.source;
                let keyboard = state.seat.get_keyboard().unwrap();
                keyboard.release_source(state, source);
            }
            typing = None;
            if let Some(done) = end.borrow_mut().take() {
                done(state, result);
            }
            TimeoutAction::Drop
        });
    if started.is_err() {
        tracing::warn!("Cannot type a login: no timer");
        if let Some(done) = done.borrow_mut().take() {
            done(state, Err(Stopped::FocusLeft));
        }
    }
}

/// The key events typing [text], and Tab and [then] with it, into the
/// window, as the keyboard is now.
fn keys_now<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    text: &str,
    then: Option<&str>,
) -> Result<Zeroizing<Vec<u32>>, Stopped> {
    let keyboard = state.seat.get_keyboard().unwrap();
    keyboard.with_xkb_state(state, |context| {
        let xkb = context.xkb().lock().unwrap();
        // SAFETY: neither outlives the closure.
        let (keymap, xkb_state) = unsafe { (xkb.keymap(), xkb.state()) };
        key_events(keymap, xkb_state, text, then)
    })
}

/// The field of [surface] that has the keyboard and takes text, if any.
fn field_of<BackendData: Backend + 'static>(
    state: &State<BackendData>,
    surface: &WlSurface,
) -> Option<Field> {
    state
        .text_fields
        .active
        .as_ref()
        .filter(|field| &field.surface == surface && field.takes_text())
        .map(|field| Field {
            is_secret: field.is_secret(),
            activation: field.activation,
        })
}

/// Whether the client of [surface], which has the keyboard, speaks
/// text-input.
fn speaks_text_input<BackendData: Backend + 'static>(
    state: &State<BackendData>,
    surface: &WlSurface,
) -> bool {
    let mut speaks = false;
    state
        .seat
        .text_input()
        .with_focused_text_input(|_, focus| speaks |= focus == surface);
    speaks
}

/// Takes the next step, or says why it ended.
fn step<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    typing: &mut Typing,
) -> Option<Result<(), Stopped>> {
    if state.is_locked() {
        return Some(Err(Stopped::SessionLocked));
    }
    let keyboard = state.seat.get_keyboard().unwrap();
    let has_focus = keyboard
        .current_focus()
        .and_then(|focus| focus.wl_surface().map(|surface| surface.into_owned()))
        .is_some_and(|surface| surface == typing.surface);
    let others_held = keyboard
        .pressed_keys()
        .iter()
        .any(|key| !typing.held.contains(&key.raw()));
    if !typing.started {
        if !has_focus || others_held {
            return (typing.since.elapsed() > WAIT).then_some(Err(if has_focus {
                Stopped::Interrupted
            } else {
                Stopped::FocusLeft
            }));
        }
        let field = field_of(state, &typing.surface);
        // Its field activates again once the window has the keyboard back.
        let focused = *typing.focused.get_or_insert_with(Instant::now);
        if field.is_none()
            && speaks_text_input(state, &typing.surface)
            && focused.elapsed() < FIELD_WAIT
        {
            return None;
        }
        let user_name = typing.user_name.expose().to_owned();
        let password = typing.password.as_ref().map(|p| p.expose().to_owned());
        let user_name = Zeroizing::new(user_name);
        let password = password.map(Zeroizing::new);
        let actions = plan(
            field,
            &user_name,
            password.as_deref().map(String::as_str),
            |text, then| keys_now(state, text, then),
        );
        match actions {
            Ok(actions) => typing.actions = actions,
            Err(stopped) => return Some(Err(stopped)),
        }
        typing.started = true;
        typing.since = Instant::now();
    }
    if !has_focus {
        return Some(Err(Stopped::FocusLeft));
    }
    if others_held {
        return Some(Err(Stopped::Interrupted));
    }
    let Some(action) = typing.actions.pop_front() else {
        return Some(Ok(()));
    };
    let action = match action {
        Action::Keys(events) => {
            let Some(&event) = events.get(typing.next) else {
                typing.next = 0;
                typing.since = Instant::now();
                return None;
            };
            typing.next += 1;
            send_key(state, typing, event);
            Action::Keys(events)
        }
        Action::Commit(text) => {
            if !crate::text_input::commit(state, &typing.surface, &text) {
                // The field went meanwhile: typed instead.
                match keys_now(state, &text, None) {
                    Ok(events) => typing.actions.push_front(Action::Keys(events)),
                    Err(stopped) => return Some(Err(stopped)),
                }
            }
            typing.since = Instant::now();
            return None;
        }
        Action::NextField { after, text } => match field_of(state, &typing.surface) {
            Some(field) if field.activation > after => Action::Commit(text),
            _ if typing.since.elapsed() > WAIT => match keys_now(state, &text, None) {
                Ok(events) => Action::Keys(events),
                Err(stopped) => return Some(Err(stopped)),
            },
            _ => Action::NextField { after, text },
        },
    };
    typing.actions.push_front(action);
    None
}

/// Sends [event] from the typing's keyboard source.
fn send_key<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    typing: &mut Typing,
    event: u32,
) {
    let keyboard = state.seat.get_keyboard().unwrap();
    let key = event & !PRESSED;
    let key_state = if event & PRESSED != 0 {
        typing.held.insert(key);
        KeyState::Pressed
    } else {
        typing.held.remove(&key);
        KeyState::Released
    };
    let keycode = Keycode::new(key);
    if let Some(((), mods_changed)) =
        keyboard.input_intercept(typing.source, state, keycode, key_state, |_, _, _| ())
    {
        // Never through an input method, which would read the login, or
        // compose it.
        keyboard.input_forward_bypassing_grab(
            state,
            keycode,
            key_state,
            SERIAL_COUNTER.next_serial(),
            InputTime::now(),
            mods_changed,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn keymap(layout: &str) -> xkb::Keymap {
        let context = xkb::Context::new(xkb::CONTEXT_NO_FLAGS);
        xkb::Keymap::new_from_names(
            &context,
            "evdev",
            "pc105",
            layout,
            "",
            None,
            xkb::KEYMAP_COMPILE_NO_FLAGS,
        )
        .expect("the keymap of the layout")
    }

    /// What a client with [keymap] reads from [events].
    fn typed(keymap: &xkb::Keymap, locked: u32, events: &[u32]) -> String {
        let mut state = xkb::State::new(keymap);
        state.update_mask(0, 0, locked, 0, 0, 0);
        let mut text = String::new();
        for &event in events {
            let keycode = Keycode::new(event & !PRESSED);
            if event & PRESSED != 0 {
                let character = state.key_get_utf32(keycode);
                if character != 0 {
                    text.push(char::from_u32(character).unwrap());
                }
                state.update_key(keycode, xkb::KeyDirection::Down);
            } else {
                state.update_key(keycode, xkb::KeyDirection::Up);
            }
        }
        text
    }

    fn events(
        keymap: &xkb::Keymap,
        locked: u32,
        user_name: &str,
        password: Option<&str>,
    ) -> Vec<u32> {
        let mut state = xkb::State::new(keymap);
        state.update_mask(0, 0, locked, 0, 0, 0);
        key_events(keymap, &state, user_name, password)
            .unwrap()
            .to_vec()
    }

    #[test]
    fn the_user_name_tab_and_password_are_typed_on_any_layout() {
        for layout in ["us", "fr", "de"] {
            let keymap = keymap(layout);
            let events = events(&keymap, 0, "Alice.B@example.org", Some("p4$$ W0rd!{|}~"));
            assert_eq!(
                typed(&keymap, 0, &events),
                "Alice.B@example.org\tp4$$ W0rd!{|}~",
                "on {layout}"
            );
        }
    }

    #[test]
    fn the_user_name_alone_has_no_tab() {
        let keymap = keymap("us");
        let events = events(&keymap, 0, "bob", None);
        assert_eq!(typed(&keymap, 0, &events), "bob");
    }

    #[test]
    fn caps_lock_is_taken_into_account() {
        let keymap = keymap("us");
        let caps = 1 << keymap.mod_get_index(xkb::MOD_NAME_CAPS);
        let events = events(&keymap, caps, "aB", Some("cD"));
        assert_eq!(typed(&keymap, caps, &events), "aB\tcD");
    }

    #[test]
    fn every_key_pressed_is_released() {
        let keymap = keymap("fr");
        let events = events(&keymap, 0, "A@b", Some("€"));
        let mut held = HashSet::new();
        for event in events {
            if event & PRESSED != 0 {
                assert!(held.insert(event & !PRESSED));
            } else {
                assert!(held.remove(&event));
            }
        }
        assert!(held.is_empty());
    }

    #[test]
    fn enter_is_never_pressed() {
        let keymap = keymap("us");
        let state = xkb::State::new(&keymap);
        for text in ["line\nbreak", "car\rriage", "tab\tbed", "esc\u{1b}"] {
            assert_eq!(
                key_events(&keymap, &state, text, None).err(),
                Some(Stopped::NotTypeable)
            );
        }
        let enter = key_of(&keymap, 0, Keysym::Return).unwrap();
        let events = events(&keymap, 0, "a", Some("b"));
        assert!(events.iter().all(|event| event & !PRESSED != enter));
    }

    #[test]
    fn a_character_the_layout_lacks_is_refused() {
        let keymap = keymap("us");
        let state = xkb::State::new(&keymap);
        assert_eq!(
            key_events(&keymap, &state, "bob", Some("é")).err(),
            Some(Stopped::NotTypeable)
        );
    }

    /// The steps [plan] makes, written out: keys as `keys(text)`.
    fn planned(field: Option<Field>, user_name: &str, password: Option<&str>) -> Vec<String> {
        let keys = |text: &str, then: Option<&str>| {
            Ok(Zeroizing::new(
                format!(
                    "{text}{}",
                    then.map(|then| format!("\t{then}")).unwrap_or_default()
                )
                .chars()
                .map(u32::from)
                .collect(),
            ))
        };
        plan(field, user_name, password, keys)
            .unwrap()
            .into_iter()
            .map(|action| match action {
                Action::Keys(events) => format!(
                    "keys({})",
                    events
                        .iter()
                        .filter_map(|&c| char::from_u32(c))
                        .collect::<String>()
                ),
                Action::Commit(text) => format!("commit({})", *text),
                Action::NextField { after, text } => format!("next({after}, {})", *text),
            })
            .collect()
    }

    #[test]
    fn without_a_field_the_login_is_typed() {
        assert_eq!(planned(None, "bob", Some("pw")), ["keys(bob\tpw)"]);
    }

    #[test]
    fn a_password_field_gets_the_password_whole() {
        let field = Field {
            is_secret: true,
            activation: 3,
        };
        assert_eq!(planned(Some(field), "bob", Some("pw")), ["commit(pw)"]);
        assert_eq!(planned(Some(field), "bob", None), ["commit(bob)"]);
    }

    #[test]
    fn another_field_gets_the_user_name_then_tab_leads_to_the_password() {
        let field = Field {
            is_secret: false,
            activation: 3,
        };
        assert_eq!(
            planned(Some(field), "bob", Some("pw")),
            ["commit(bob)", "keys(\t)", "next(3, pw)"]
        );
        assert_eq!(planned(Some(field), "bob", None), ["commit(bob)"]);
    }
}
