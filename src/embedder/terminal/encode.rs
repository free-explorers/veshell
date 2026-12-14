//! What a key press or a mouse event writes to the terminal: the xterm
//! sequences, in the terminal's current modes.

use alacritty_terminal::term::TermMode;
use smithay::input::keyboard::{Keysym, ModifiersState};

/// The bytes a key press sends, or none for a key that types nothing (a lone
/// modifier). [keysym] is the key with the layout and modifiers applied,
/// [latin] the same key on the layout's Latin level, which Ctrl chords use
/// whatever the layout.
pub fn encode_key(
    keysym: Keysym,
    latin: Option<Keysym>,
    mods: ModifiersState,
    mode: TermMode,
) -> Option<Vec<u8>> {
    let modifier = 1 + mods.shift as u8 + 2 * mods.alt as u8 + 4 * mods.ctrl as u8;
    let modified = modifier > 1;

    // Cursor and editing keys: CSI sequences, with the modifiers as a
    // parameter when any is held.
    let cursor = |final_byte: char| -> Vec<u8> {
        if modified {
            format!("\x1b[1;{modifier}{final_byte}").into_bytes()
        } else if mode.contains(TermMode::APP_CURSOR) {
            format!("\x1bO{final_byte}").into_bytes()
        } else {
            format!("\x1b[{final_byte}").into_bytes()
        }
    };
    let tilde = |number: u8| -> Vec<u8> {
        if modified {
            format!("\x1b[{number};{modifier}~").into_bytes()
        } else {
            format!("\x1b[{number}~").into_bytes()
        }
    };
    let function = |final_byte: char| -> Vec<u8> {
        if modified {
            format!("\x1b[1;{modifier}{final_byte}").into_bytes()
        } else {
            format!("\x1bO{final_byte}").into_bytes()
        }
    };
    let with_alt = |bytes: &[u8]| -> Vec<u8> {
        let mut out = Vec::with_capacity(bytes.len() + 1);
        if mods.alt {
            out.push(0x1b);
        }
        out.extend_from_slice(bytes);
        out
    };

    let named = match keysym {
        Keysym::Up | Keysym::KP_Up => Some(cursor('A')),
        Keysym::Down | Keysym::KP_Down => Some(cursor('B')),
        Keysym::Right | Keysym::KP_Right => Some(cursor('C')),
        Keysym::Left | Keysym::KP_Left => Some(cursor('D')),
        Keysym::Home | Keysym::KP_Home => Some(cursor('H')),
        Keysym::End | Keysym::KP_End => Some(cursor('F')),
        Keysym::Insert | Keysym::KP_Insert => Some(tilde(2)),
        Keysym::Delete | Keysym::KP_Delete => Some(tilde(3)),
        Keysym::Page_Up | Keysym::KP_Page_Up => Some(tilde(5)),
        Keysym::Page_Down | Keysym::KP_Page_Down => Some(tilde(6)),
        Keysym::F1 => Some(function('P')),
        Keysym::F2 => Some(function('Q')),
        Keysym::F3 => Some(function('R')),
        Keysym::F4 => Some(function('S')),
        Keysym::F5 => Some(tilde(15)),
        Keysym::F6 => Some(tilde(17)),
        Keysym::F7 => Some(tilde(18)),
        Keysym::F8 => Some(tilde(19)),
        Keysym::F9 => Some(tilde(20)),
        Keysym::F10 => Some(tilde(21)),
        Keysym::F11 => Some(tilde(23)),
        Keysym::F12 => Some(tilde(24)),
        Keysym::Return => Some(with_alt(b"\r")),
        Keysym::KP_Enter if mode.contains(TermMode::APP_KEYPAD) => Some(b"\x1bOM".to_vec()),
        Keysym::KP_Enter => Some(with_alt(b"\r")),
        Keysym::ISO_Left_Tab => Some(b"\x1b[Z".to_vec()),
        Keysym::Tab if mods.shift => Some(b"\x1b[Z".to_vec()),
        Keysym::Tab => Some(with_alt(b"\t")),
        Keysym::BackSpace if mods.ctrl => Some(with_alt(b"\x08")),
        Keysym::BackSpace => Some(with_alt(b"\x7f")),
        Keysym::Escape => Some(with_alt(b"\x1b")),
        _ => None,
    };
    if named.is_some() {
        return named;
    }

    if mods.ctrl {
        let base = latin.unwrap_or(keysym).key_char().or(keysym.key_char());
        if let Some(control) = base.and_then(control_byte) {
            return Some(with_alt(&[control]));
        }
    }

    let character = keysym.key_char().filter(|c| !c.is_control())?;
    let mut text = [0u8; 4];
    Some(with_alt(character.encode_utf8(&mut text).as_bytes()))
}

/// The control character Ctrl turns [character] into, as xterm does.
fn control_byte(character: char) -> Option<u8> {
    match character {
        'a'..='z' => Some(character as u8 - b'a' + 1),
        'A'..='Z' => Some(character as u8 - b'A' + 1),
        '@' | ' ' | '2' => Some(0),
        '[' | '3' => Some(0x1b),
        '\\' | '4' => Some(0x1c),
        ']' | '5' => Some(0x1d),
        '^' | '6' | '~' => Some(0x1e),
        '_' | '7' | '-' | '/' => Some(0x1f),
        '8' | '?' => Some(0x7f),
        _ => None,
    }
}

/// A mouse event the terminal's application asked to receive.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MouseEvent {
    /// A button (0 left, 1 middle, 2 right) pressed.
    Press(u8),
    Release(u8),
    /// The pointer moved, a button held (drag) or not.
    Motion(Option<u8>),
    /// A wheel notch: up or down.
    Wheel {
        up: bool,
    },
}

/// The report of [event] at the cell ([column], [line]), counted from zero,
/// or none when the terminal's mode does not ask for it.
pub fn encode_mouse(
    event: MouseEvent,
    column: usize,
    line: usize,
    mods: ModifiersState,
    mode: TermMode,
) -> Option<Vec<u8>> {
    if !mode.intersects(TermMode::MOUSE_MODE) {
        return None;
    }
    let (mut button, release) = match event {
        MouseEvent::Press(button) => (button, false),
        MouseEvent::Release(button) => (button, true),
        MouseEvent::Motion(held) => {
            let reported = match held {
                Some(_) => mode.intersects(TermMode::MOUSE_DRAG | TermMode::MOUSE_MOTION),
                None => mode.contains(TermMode::MOUSE_MOTION),
            };
            if !reported {
                return None;
            }
            (32 + held.unwrap_or(3), false)
        }
        MouseEvent::Wheel { up } => (if up { 64 } else { 65 }, false),
    };
    button += 4 * mods.shift as u8 + 8 * mods.alt as u8 + 16 * mods.ctrl as u8;

    if mode.contains(TermMode::SGR_MOUSE) {
        let final_byte = if release { 'm' } else { 'M' };
        return Some(
            format!("\x1b[<{button};{};{}{final_byte}", column + 1, line + 1).into_bytes(),
        );
    }

    // The legacy encoding: a release has no button, coordinates past 222 do
    // not fit (UTF-8 mode stretches them to 2015).
    if release {
        button = 3 + (button & !3);
    }
    let limit = if mode.contains(TermMode::UTF8_MOUSE) {
        2015
    } else {
        222
    };
    if column >= limit || line >= limit {
        return None;
    }
    let mut out = b"\x1b[M".to_vec();
    for value in [button as u32 + 32, column as u32 + 33, line as u32 + 33] {
        if mode.contains(TermMode::UTF8_MOUSE) {
            let mut buffer = [0u8; 4];
            let character = char::from_u32(value)?;
            out.extend_from_slice(character.encode_utf8(&mut buffer).as_bytes());
        } else {
            out.push(value as u8);
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mods(ctrl: bool, alt: bool, shift: bool) -> ModifiersState {
        ModifiersState {
            ctrl,
            alt,
            shift,
            ..Default::default()
        }
    }

    fn key(keysym: Keysym, mods: ModifiersState, mode: TermMode) -> Vec<u8> {
        encode_key(keysym, None, mods, mode).unwrap()
    }

    #[test]
    fn arrows_follow_the_cursor_mode_and_modifiers() {
        let none = ModifiersState::default();
        assert_eq!(key(Keysym::Up, none, TermMode::empty()), b"\x1b[A");
        assert_eq!(key(Keysym::Up, none, TermMode::APP_CURSOR), b"\x1bOA");
        assert_eq!(
            key(Keysym::Left, mods(true, false, false), TermMode::APP_CURSOR),
            b"\x1b[1;5D"
        );
        assert_eq!(
            key(Keysym::Page_Up, mods(false, false, true), TermMode::empty()),
            b"\x1b[5;2~"
        );
        assert_eq!(key(Keysym::F1, none, TermMode::empty()), b"\x1bOP");
        assert_eq!(key(Keysym::F5, none, TermMode::empty()), b"\x1b[15~");
    }

    #[test]
    fn ctrl_chords_type_control_characters_on_any_layout() {
        let ctrl = mods(true, false, false);
        assert_eq!(key(Keysym::c, ctrl, TermMode::empty()), [3]);
        // A Cyrillic layout: the Latin level decides.
        assert_eq!(
            encode_key(
                Keysym::Cyrillic_es,
                Some(Keysym::c),
                ctrl,
                TermMode::empty()
            )
            .unwrap(),
            [3]
        );
        assert_eq!(key(Keysym::bracketleft, ctrl, TermMode::empty()), [0x1b]);
        assert_eq!(key(Keysym::space, ctrl, TermMode::empty()), [0]);
        assert_eq!(
            key(Keysym::r, mods(true, true, false), TermMode::empty()),
            [0x1b, 0x12]
        );
    }

    #[test]
    fn text_and_editing_keys() {
        let none = ModifiersState::default();
        assert_eq!(key(Keysym::eacute, none, TermMode::empty()), "é".as_bytes());
        assert_eq!(
            key(Keysym::f, mods(false, true, false), TermMode::empty()),
            b"\x1bf"
        );
        assert_eq!(key(Keysym::Return, none, TermMode::empty()), b"\r");
        assert_eq!(key(Keysym::BackSpace, none, TermMode::empty()), [0x7f]);
        assert_eq!(
            key(Keysym::ISO_Left_Tab, none, TermMode::empty()),
            b"\x1b[Z"
        );
        assert_eq!(
            encode_key(Keysym::Shift_L, None, none, TermMode::empty()),
            None
        );
    }

    #[test]
    fn mouse_reports_follow_the_mode() {
        let none = ModifiersState::default();
        assert_eq!(
            encode_mouse(MouseEvent::Press(0), 4, 2, none, TermMode::empty()),
            None
        );
        let sgr = TermMode::MOUSE_REPORT_CLICK | TermMode::SGR_MOUSE;
        assert_eq!(
            encode_mouse(MouseEvent::Press(0), 4, 2, none, sgr).unwrap(),
            b"\x1b[<0;5;3M"
        );
        assert_eq!(
            encode_mouse(MouseEvent::Release(0), 4, 2, none, sgr).unwrap(),
            b"\x1b[<0;5;3m"
        );
        assert_eq!(
            encode_mouse(MouseEvent::Wheel { up: true }, 0, 0, none, sgr).unwrap(),
            b"\x1b[<64;1;1M"
        );
        // Motion without a button only in any-motion mode.
        assert_eq!(
            encode_mouse(MouseEvent::Motion(None), 0, 0, none, sgr),
            None
        );
        assert_eq!(
            encode_mouse(
                MouseEvent::Release(2),
                0,
                0,
                none,
                TermMode::MOUSE_REPORT_CLICK
            )
            .unwrap(),
            [0x1b, b'[', b'M', 35, 33, 33]
        );
    }
}
