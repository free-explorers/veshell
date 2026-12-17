//! The input methods (IBus, fcitx5) of the applications that speak
//! `zwp_text_input_v3`, relayed through `zwp_input_method_v2`: the text an
//! input method composes goes to the field with the keyboard, and its
//! candidates are a popup next to the field's cursor. Without one, the
//! compositor stays its fields' input method (see `crate::text_input`).
//!
//! An input method reads the keys and types its own: only one of the known
//! ones, unsandboxed, may be one. It reads only the keys of the field that
//! took it, never a password field's nor the logins the compositor types.

use std::cell::Cell;
use std::os::unix::fs::FileExt;
use std::path::Path;

use smithay::backend::input::{Event, InputEvent, InputTime, KeyState, KeyboardKeyEvent};
use smithay::input::keyboard::{Keycode, KeymapFile, KeymapFileId};
use smithay::reexports::wayland_server::protocol::wl_surface::WlSurface;
use smithay::reexports::wayland_server::{Client, DisplayHandle};
use smithay::utils::{Logical, Point, Rectangle, SERIAL_COUNTER};
use smithay::wayland::input_method::{InputMethodHandler, InputMethodSeat, PopupSurface};
use smithay::wayland::virtual_keyboard::{VirtualKeyboardBackend, VirtualKeyboardHandler};
use tracing::{info, warn};

use crate::backend::Backend;
use crate::meta_window_state::meta_popup::MetaPopupCategory;
use crate::meta_window_state::{get_flatpack_app_id_from_pid, get_snap_app_id_from_pid};
use crate::state::State;
use crate::wayland::wayland::get_surface_id;

/// The executables of the input methods that may read and type the keys.
const INPUT_METHODS: &[&str] = &["ibus-wayland", "fcitx5"];

/// Whether [client] may be the input method: a known one, unsandboxed.
pub fn is_input_method(display: &DisplayHandle, client: &Client) -> bool {
    let Ok(credentials) = client.get_credentials(display) else {
        return false;
    };
    let pid = credentials.pid;
    // The name first: it rules out nearly every client at once.
    pid > 0
        && std::fs::read_link(format!("/proc/{pid}/exe"))
            .is_ok_and(|executable| is_input_method_executable(&executable))
        && !get_flatpack_app_id_from_pid(pid).0
        && !get_snap_app_id_from_pid(pid).0
}

fn is_input_method_executable(executable: &Path) -> bool {
    executable
        .file_name()
        .and_then(|name| name.to_str())
        .is_some_and(|name| INPUT_METHODS.contains(&name))
}

/// Whether the keys go around the input method: all but those of the
/// active field, which has the keyboard (see `crate::text_input`), unless it
/// is a password's. An input method may keep its grab once its field is
/// gone, and a field that takes no input method (a password's, often) says
/// nothing (the logins the compositor types always go around it).
pub fn keys_bypass_input_method<BackendData: Backend + 'static>(
    state: &State<BackendData>,
) -> bool {
    !state
        .text_fields
        .active
        .as_ref()
        .is_some_and(|field| !field.is_secret())
}

/// Forwards a key to the window with the keyboard: through the input method
/// only when [`keys_bypass_input_method`] says it may read it.
pub fn forward_key<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    keycode: Keycode,
    key_state: KeyState,
    time: InputTime,
    mods_changed: bool,
) {
    let keyboard = state.keyboard.clone();
    let serial = SERIAL_COUNTER.next_serial();
    if keys_bypass_input_method(state) {
        keyboard.input_forward_bypassing_grab(
            state,
            keycode,
            key_state,
            serial,
            time,
            mods_changed,
        );
    } else {
        keyboard.input_forward(state, keycode, key_state, serial, time, mods_changed);
    }
}

impl<BackendData: Backend + 'static> InputMethodHandler for State<BackendData> {
    fn new_popup(&mut self, surface: PopupSurface) {
        show_popup(self, &surface);
    }

    fn popup_repositioned(&mut self, surface: PopupSurface) {
        let surface_id = get_surface_id(surface.wl_surface());
        let Some(id) = self
            .meta_window_state
            .meta_popup_id_per_surface_id
            .get(&surface_id)
            .cloned()
        else {
            return show_popup(self, &surface);
        };
        if let Some((_, parent_relative)) = placement(self, &surface) {
            self.move_meta_popup(&id, parent_relative);
        }
    }

    fn dismiss_popup(&mut self, surface: PopupSurface) {
        let surface_id = get_surface_id(surface.wl_surface());
        if let Some(id) = self
            .meta_window_state
            .meta_popup_id_per_surface_id
            .get(&surface_id)
            .cloned()
        {
            self.remove_meta_popup(&id);
        }
    }

    fn parent_geometry(&self, parent: &WlSurface) -> Rectangle<i32, Logical> {
        self.get_meta_window(get_surface_id(parent))
            .and_then(|window| window.geometry.map(|geometry| geometry.0))
            .unwrap_or_default()
    }
}

/// The window [surface]'s popup is shown over, and where in its box: below
/// the cursor of the field.
fn placement<BackendData: Backend + 'static>(
    state: &State<BackendData>,
    surface: &PopupSurface,
) -> Option<(String, Point<i32, Logical>)> {
    let parent = surface.get_parent()?;
    let window = state.get_meta_window(get_surface_id(&parent.surface))?;
    let cursor = surface.text_input_rectangle();
    let box_origin = window
        .geometry
        .as_ref()
        .map(|geometry| geometry.0.loc)
        .unwrap_or_default();
    let parent_relative = Point::from((
        cursor.loc.x - box_origin.x,
        cursor.loc.y + cursor.size.h - box_origin.y,
    ));
    Some((window.id, parent_relative))
}

fn show_popup<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    surface: &PopupSurface,
) {
    let surface_id = get_surface_id(surface.wl_surface());
    if state
        .meta_window_state
        .meta_popup_id_per_surface_id
        .contains_key(&surface_id)
    {
        return;
    }
    let Some((parent, parent_relative)) = placement(state, surface) else {
        return;
    };
    info!(surface_id, %parent, "Input method popup shown");
    state.publish_popup(
        surface.wl_surface(),
        surface_id,
        parent,
        parent_relative,
        MetaPopupCategory::Tooltip,
    );
}

impl<BackendData: Backend + 'static> VirtualKeyboardHandler for State<BackendData> {
    /// The keys the input method lets through, typed with the seat's keymap:
    /// to the window, around its grab. Any other virtual keyboard's are
    /// refused.
    fn process_virtual_keyboard_event(&mut self, event: InputEvent<VirtualKeyboardBackend>) {
        let InputEvent::Keyboard { event } = event else {
            return;
        };
        let device = event.device();
        let grab_client = self.seat.input_method().keyboard_grab_client();
        if grab_client.is_none() || grab_client != device.client() {
            return;
        }
        let keyboard = self.seat.get_keyboard().unwrap();
        if let Some(keymap) = device.keymap() {
            if !reads_as(&keymap, &keyboard.keymap_file()) {
                warn!("Input method keys with a keymap of its own: not forwarded");
                return;
            }
        }
        let keycode: Keycode = event.key_code();
        let key_state: KeyState = event.state();
        keyboard.input_forward_bypassing_grab(
            self,
            keycode,
            key_state,
            SERIAL_COUNTER.next_serial(),
            event.time(),
            true,
        );
    }
}

thread_local! {
    /// The last keymaps [`reads_as`] compared, and whether they read the same:
    /// an input method's stays the same from key to key.
    static COMPARED: Cell<Option<(KeymapFileId, KeymapFileId, bool)>> = const { Cell::new(None) };
}

/// Whether the keymap [keymap] reads as the seat's [seat].
fn reads_as(keymap: &KeymapFile, seat: &KeymapFile) -> bool {
    let ids = (keymap.id(), seat.id());
    if ids.0 == ids.1 {
        return true;
    }
    if let Some((a, b, same)) = COMPARED.get() {
        if (a, b) == ids {
            return same;
        }
    }
    let same = same_keymap(keymap, seat);
    COMPARED.set(Some((ids.0, ids.1, same)));
    same
}

/// Whether two keymaps read the same.
fn same_keymap(a: &KeymapFile, b: &KeymapFile) -> bool {
    fn read(keymap: &KeymapFile) -> Option<Vec<u8>> {
        let mut content = None;
        keymap
            .with_fd(false, |fd, size| {
                let Ok(fd) = fd.try_clone_to_owned() else {
                    return;
                };
                let mut bytes = vec![0; size];
                if std::fs::File::from(fd).read_exact_at(&mut bytes, 0).is_ok() {
                    content = Some(bytes);
                }
            })
            .ok()?;
        content
    }
    match (read(a), read(b)) {
        (Some(a), Some(b)) => a == b,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_known_input_methods_are_ones() {
        for executable in [
            "/usr/lib/ibus/ibus-wayland",
            "/usr/bin/fcitx5",
            "/nix/store/x-fcitx5/bin/fcitx5",
        ] {
            assert!(
                is_input_method_executable(Path::new(executable)),
                "{executable}"
            );
        }
        for executable in [
            "/usr/bin/foot",
            "/usr/bin/fcitx5-configtool",
            "/tmp/ibus-wayland.sh",
            "/",
        ] {
            assert!(
                !is_input_method_executable(Path::new(executable)),
                "{executable}"
            );
        }
    }
}
