use smithay::reexports::wayland_protocols::xdg::shell::server::xdg_toplevel;
use smithay::reexports::wayland_server::protocol::wl_surface::WlSurface;
use smithay::utils::SERIAL_COUNTER;
use smithay::wayland::compositor::with_states;
use smithay::wayland::seat::WaylandFocus;
use smithay::wayland::shell::xdg;
use smithay::wayland::xwayland_shell::XWAYLAND_SHELL_ROLE;

use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;

use crate::focus::{KeyboardFocusTarget, PointerFocusTarget};
use crate::state::State;
use crate::wayland::wayland::get_surface_id;

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ActivateWindowPayload {
    pub(crate) surface_id: u64,
    pub(crate) activate: bool,
}

pub fn activate_window<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    tracing::info!("activate_window");
    let args = method_call.arguments().unwrap().clone();
    let payload: ActivateWindowPayload = serde_json::from_value(args).unwrap();

    // While the game owns the input the compositor keeps the focus it set on
    // entry; the shell's focus churn (the zoom route takes focus) must not
    // unfocus the client mid-game.
    if !payload.activate
        && data
            .meta_window_state
            .meta_window_in_gaming_mode
            .as_ref()
            .and_then(|id| data.meta_window_state.meta_windows.get(id))
            .is_some_and(|window| window.surface_id == payload.surface_id)
    {
        tracing::debug!("ignoring client deactivation while a game owns the input");
        result.success(None);
        return;
    }

    let pointer = data.seat.get_pointer().unwrap();

    if pointer.is_grabbed() {
        result.success(None);
        return;
    }

    // A press that landed on one of the window's own popups must not
    // re-activate/raise the parent. Raising the parent puts it above its
    // popup, so the popup's client sees the press as "outside" itself and
    // dismisses the menu on mouse-down instead of activating the item on
    // mouse-up. Such a press is inert for a parent that holds the keyboard;
    // one that does not (the pointer entered the tile over its popup) only
    // takes the keyboard, without being raised.
    let over_popup = payload.activate && pointer_over_popup(data);
    if over_popup && holds_keyboard(data, payload.surface_id) {
        tracing::info!("activate_window: ignored, pointer is over a popup");
        result.success(None);
        return;
    }

    let Some(wl_surface) = data.surfaces.get(&payload.surface_id).cloned() else {
        result.error(
            "surface_doesnt_exist".to_string(),
            format!("Surface {} doesn't exist", payload.surface_id),
            None,
        );
        return;
    };

    if payload.activate {
        return match focus_surface_stacked(data, &wl_surface, !over_popup) {
            Ok(()) => result.success(None),
            Err((code, message)) => result.error(code.to_string(), message, None),
        };
    }

    let keyboard = data.seat.get_keyboard().unwrap();
    let serial = SERIAL_COUNTER.next_serial();

    let role = with_states(&wl_surface, |states| states.role);
    match role {
        Some(xdg::XDG_TOPLEVEL_ROLE) => {
            let Some(toplevel) = data.xdg_toplevels.get(&payload.surface_id).cloned() else {
                result.error(
                    "toplevel_doesnt_exist".to_string(),
                    format!("Toplevel {} doesn't exist", payload.surface_id),
                    None,
                );
                return;
            };

            // Keep the maximized size in the configure: a state-only
            // deactivation configure with no size lets the client fall back to
            // its minimum size instead of staying tiled.
            let maximized_size = data
                .get_meta_window(payload.surface_id)
                .and_then(|meta_window| meta_window.maximized_size());

            toplevel.with_pending_state(|state| {
                state.states.unset(xdg_toplevel::State::Activated);
                if let Some(size) = maximized_size {
                    state.size = Some(size);
                }
            });
            toplevel.send_pending_configure();

            let target = KeyboardFocusTarget::WlSurface(wl_surface);
            data.lock.forget_keyboard_focus(&target);
            if keyboard.current_focus() == Some(target) {
                keyboard.set_focus(data, None, serial);
            }

            result.success(None);
        }
        Some(XWAYLAND_SHELL_ROLE) => {
            let Some(x11_surface) = data.x11_surface_per_wl_surface.get(&wl_surface).cloned()
            else {
                result.error(
                    "x11_surface_doesnt_exist".to_string(),
                    format!("X11 Surface {} doesn't exist", payload.surface_id),
                    None,
                );
                return;
            };
            x11_surface.set_activated(false).unwrap();

            let target = KeyboardFocusTarget::X11Surface(x11_surface);
            data.lock.forget_keyboard_focus(&target);
            if keyboard.current_focus() == Some(target) {
                keyboard.set_focus(data, None, serial);
            }

            result.success(None);
        }
        _ => {
            result.error(
                "invalid_surface_role".to_string(),
                format!("Surface {} has an invalid role", payload.surface_id),
                None,
            );
        }
    }
}

/// Gives `target` the keyboard, or, while the session is locked, records it
/// as the focus to restore on unlock: a locked session never hands the
/// keyboard to a client.
fn set_keyboard_focus<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    keyboard: &smithay::input::keyboard::KeyboardHandle<State<BackendData>>,
    target: KeyboardFocusTarget,
    serial: smithay::utils::Serial,
) {
    if data.is_locked() {
        data.lock.defer_keyboard_focus(Some(target));
    } else {
        keyboard.set_focus(data, Some(target), serial);
    }
}

/// Focuses and raises the toplevel displayed by `wl_surface`, and records it as
/// the most recently focused window.
///
/// Shared by the shell's `activate_window` request and the notification
/// `ActivationToken` path: both stand for an explicit user action, so the
/// window is brought forward. Returns `(error code, message)` when the surface
/// is not a focusable toplevel.
pub(crate) fn focus_surface<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    wl_surface: &WlSurface,
) -> Result<(), (&'static str, String)> {
    focus_surface_stacked(data, wl_surface, true)
}

/// [`focus_surface`], raising an X11 window only when `raise`.
fn focus_surface_stacked<BackendData: Backend + 'static>(
    data: &mut State<BackendData>,
    wl_surface: &WlSurface,
    raise: bool,
) -> Result<(), (&'static str, String)> {
    let surface_id = get_surface_id(wl_surface);
    let serial = SERIAL_COUNTER.next_serial();
    let keyboard = data.keyboard.clone();

    let role = with_states(wl_surface, |states| states.role);
    match role {
        Some(xdg::XDG_TOPLEVEL_ROLE) => {
            let Some(toplevel) = data.xdg_toplevels.get(&surface_id).cloned() else {
                return Err((
                    "toplevel_doesnt_exist",
                    format!("Toplevel {surface_id} doesn't exist"),
                ));
            };

            // Keep the maximized size in the configure: a state-only
            // activation configure with no size lets the client fall back to
            // its minimum size instead of staying tiled.
            let maximized_size = data
                .get_meta_window(surface_id)
                .and_then(|meta_window| meta_window.maximized_size());

            toplevel.with_pending_state(|state| {
                state.states.set(xdg_toplevel::State::Activated);
                if let Some(size) = maximized_size {
                    state.size = Some(size);
                }
            });
            toplevel.send_pending_configure();

            set_keyboard_focus(
                data,
                &keyboard,
                KeyboardFocusTarget::WlSurface(wl_surface.clone()),
                serial,
            );
            if let Some(meta_window) = data.get_meta_window(surface_id) {
                data.meta_window_state
                    .record_meta_window_focus(&meta_window.id);
            }

            Ok(())
        }
        Some(XWAYLAND_SHELL_ROLE) => {
            let Some(x11_surface) = data.x11_surface_per_wl_surface.get(wl_surface).cloned() else {
                return Err((
                    "x11_surface_doesnt_exist",
                    format!("X11 Surface {surface_id} doesn't exist"),
                ));
            };
            x11_surface.set_activated(true).unwrap();

            if !x11_surface.is_override_redirect() {
                if raise {
                    let _ = data
                        .xwayland_state
                        .as_mut()
                        .unwrap()
                        .xwm
                        .as_mut()
                        .unwrap()
                        .raise_window(&x11_surface);
                }

                set_keyboard_focus(
                    data,
                    &keyboard,
                    KeyboardFocusTarget::X11Surface(x11_surface.clone()),
                    serial,
                );
                if let Some(meta_window) = data.get_meta_window(surface_id) {
                    data.meta_window_state
                        .record_meta_window_focus(&meta_window.id);
                }
            }

            Ok(())
        }
        _ => Err((
            "invalid_surface_role",
            format!("Surface {surface_id} has an invalid role"),
        )),
    }
}

/// Whether the client surface `surface_id` has the keyboard.
fn holds_keyboard<BackendData: Backend + 'static>(
    data: &State<BackendData>,
    surface_id: u64,
) -> bool {
    data.keyboard
        .current_focus()
        .and_then(|focus| focus.wl_surface().map(|surface| get_surface_id(&surface)))
        == Some(surface_id)
}

/// Whether the seat pointer is currently focused on a popup: an X11
/// override-redirect window or a Wayland xdg-popup.
///
/// `PointerFocusTarget::from(&WlSurface)` always yields the `WlSurface`
/// variant, even for X11-backed surfaces, so resolve the wl_surface against
/// the X11 associations before falling back to the xdg-popup list.
fn pointer_over_popup<BackendData: Backend + 'static>(data: &State<BackendData>) -> bool {
    match data.pointer_focus.as_ref().map(|(target, _)| target) {
        Some(PointerFocusTarget::X11Surface(surface)) => surface.is_override_redirect(),
        Some(PointerFocusTarget::WlSurface(surface)) => {
            if let Some(x11_surface) = data.x11_surface_per_wl_surface.get(surface) {
                return x11_surface.is_override_redirect();
            }
            data.xdg_popups.contains_key(&get_surface_id(surface))
        }
        None => false,
    }
}
