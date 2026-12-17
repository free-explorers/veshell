//! The input methods (IBus, fcitx5) of the applications that speak
//! `zwp_text_input_v3`, relayed through `zwp_input_method_v2`: the text an
//! input method composes goes to the field with the keyboard, and its
//! candidates are a popup next to the field's cursor. Without one, the
//! compositor stays its fields' input method (see `crate::text_input`).
//!
//! An input method reads the keys and types its own: only one of the known
//! ones, unsandboxed, may be one. It reads only the keys of the field that
//! took it, never a password field's nor the logins the compositor types.

use std::cell::RefCell;
use std::os::unix::fs::FileExt;
use std::path::Path;

use smithay::backend::input::{Event, InputEvent, InputTime, KeyState, KeyboardKeyEvent};
use smithay::input::keyboard::{Keycode, KeymapFile};
use smithay::reexports::wayland_server::protocol::wl_surface::WlSurface;
use smithay::reexports::wayland_server::{Client, DisplayHandle, Resource};
use smithay::utils::{Logical, Point, Rectangle, SERIAL_COUNTER};
use smithay::wayland::compositor::{self, with_states};
use smithay::wayland::input_method::{InputMethodHandler, InputMethodSeat, PopupSurface};
use smithay::wayland::seat::WaylandFocus;
use smithay::wayland::shell::xdg::SurfaceCachedState;
use smithay::wayland::virtual_keyboard::{VirtualKeyboardBackend, VirtualKeyboardHandler};
use tracing::{info, warn};
use uuid::Uuid;

use crate::backend::Backend;
use crate::meta_window_state::meta_popup::{MetaPopup, MetaPopupCategory, MetaPopupPatch};
use crate::meta_window_state::{get_flatpack_app_id_from_pid, get_snap_app_id_from_pid};
use crate::state::State;
use crate::wayland::wayland::{get_surface_id, WlSurfaceVeshellState};

/// The executables of the input methods that may read and type the keys.
const INPUT_METHODS: &[&str] = &["ibus-wayland", "fcitx5"];

/// Whether [client] may be the input method: a known one, unsandboxed.
pub fn is_input_method(display: &DisplayHandle, client: &Client) -> bool {
    let Ok(credentials) = client.get_credentials(display) else {
        return false;
    };
    let pid = credentials.pid;
    if pid <= 0 || get_flatpack_app_id_from_pid(pid).0 || get_snap_app_id_from_pid(pid).0 {
        return false;
    }
    std::fs::read_link(format!("/proc/{pid}/exe"))
        .is_ok_and(|executable| is_input_method_executable(&executable))
}

fn is_input_method_executable(executable: &Path) -> bool {
    executable
        .file_name()
        .and_then(|name| name.to_str())
        .is_some_and(|name| INPUT_METHODS.contains(&name))
}

/// Whether the keys go around the input method: all but those of a field
/// that took it, its window's with the keyboard, and not a password's. An
/// input method may keep its grab once its field is gone, and a field that
/// takes no input method (a password's, often) says nothing (the logins the
/// compositor types always go around it).
pub fn keys_bypass_input_method<BackendData: Backend + 'static>(
    state: &State<BackendData>,
) -> bool {
    let focus = state
        .seat
        .get_keyboard()
        .and_then(|keyboard| keyboard.current_focus())
        .and_then(|focus| focus.wl_surface().map(|surface| surface.into_owned()));
    !state.text_fields.active.as_ref().is_some_and(|field| {
        !field.is_secret() && field.surface.is_alive() && focus.as_ref() == Some(&field.surface)
    })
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
        let Some((_, parent_relative, position)) = placement(self, &surface) else {
            return;
        };
        if let Some(popup) = self.meta_window_state.meta_popups.get_mut(&id) {
            popup.parent_relative = Some(parent_relative.into());
        }
        self.patch_meta_popup(
            MetaPopupPatch::UpdatePosition {
                id: id.clone(),
                value: position.into(),
            },
            true,
        );
        self.clamp_meta_popup_to_tile(&id);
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

/// The window [surface]'s popup is shown over, where in its box and where in
/// its tile: below the cursor of the field.
fn placement<BackendData: Backend + 'static>(
    state: &State<BackendData>,
    surface: &PopupSurface,
) -> Option<(String, Point<i32, Logical>, Point<i32, Logical>)> {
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
    let position = state
        .meta_window_state
        .popup_tile_position(&window.id, parent_relative)
        .unwrap_or(parent_relative);
    Some((window.id, parent_relative, position))
}

fn show_popup<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    surface: &PopupSurface,
) {
    let Some((parent, parent_relative, position)) = placement(state, surface) else {
        return;
    };
    let wl_surface = surface.wl_surface();
    let surface_id = with_states(wl_surface, |surface_data| {
        surface_data
            .data_map
            .get::<RefCell<WlSurfaceVeshellState>>()
            .map(|veshell| veshell.borrow().surface_id)
    });
    let Some(surface_id) = surface_id else {
        return;
    };
    if state
        .meta_window_state
        .meta_popup_id_per_surface_id
        .contains_key(&surface_id)
    {
        return;
    }
    let scale_ratio = state
        .meta_window_state
        .meta_windows
        .get(&parent)
        .map_or(1.0, |window| window.scale_ratio);
    let geometry = with_states(wl_surface, |surface_data| {
        surface_data
            .cached_state
            .get::<SurfaceCachedState>()
            .current()
            .geometry
            .map(Into::into)
    });
    info!(surface_id, %parent, "Input method popup shown");
    let popup = state.create_meta_popup(MetaPopup {
        id: Uuid::new_v4().hyphenated().to_string(),
        category: MetaPopupCategory::Tooltip,
        parent,
        position: position.into(),
        native_root: None,
        parent_relative: Some(parent_relative.into()),
        surface_id,
        scale_ratio,
        geometry,
    });
    state
        .meta_window_state
        .meta_popup_id_per_surface_id
        .insert(surface_id, popup.id.clone());
    compositor::add_post_commit_hook(wl_surface, |state: &mut State<BackendData>, _, surface| {
        let Some(id) = state
            .meta_window_state
            .meta_popup_id_per_surface_id
            .get(&get_surface_id(surface))
            .cloned()
        else {
            return;
        };
        let geometry = with_states(surface, |surface_data| {
            surface_data
                .cached_state
                .get::<SurfaceCachedState>()
                .current()
                .geometry
                .map(Into::into)
        });
        state.patch_meta_popup(
            MetaPopupPatch::UpdateGeometry {
                id: id.clone(),
                value: geometry,
            },
            true,
        );
        state.clamp_meta_popup_to_tile(&id);
    });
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
            if keymap.id() != keyboard.keymap_file().id()
                && !same_keymap(&keymap, &keyboard.keymap_file())
            {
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
