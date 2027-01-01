use std::collections::{HashMap, HashSet};
use std::os::fd::OwnedFd;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use smithay::backend::allocator::dmabuf::Dmabuf;
use smithay::backend::input::{InputTime, KeyState};
use smithay::backend::renderer::gles::ffi::Gles2;
use smithay::backend::renderer::gles::GlesTexture;
use smithay::delegate_dispatch2;
use smithay::desktop::{Space, Window};
use smithay::input::dnd::{DnDGrab, DndGrabHandler, GrabType, Source};
use smithay::input::keyboard::{KeyboardHandle, LedState};
use smithay::input::pointer::{CursorImageStatus, Focus, PointerHandle};
use smithay::input::tablet::TabletSeatHandler;
use smithay::input::{Seat, SeatHandler, SeatState};
use smithay::output::{Output, Scale};
use smithay::reexports::calloop::generic::Generic;
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::calloop::{Interest, LoopHandle, Mode, PostAction};
use smithay::reexports::input;
use smithay::reexports::wayland_protocols::xdg::shell::server::xdg_toplevel::WmCapabilities;
use smithay::reexports::wayland_server::protocol::wl_buffer;
use smithay::reexports::wayland_server::protocol::wl_surface::WlSurface;
use smithay::reexports::wayland_server::{Display, DisplayHandle, Resource};
use smithay::reexports::x11rb::protocol::xproto::Window as X11Window;
use smithay::utils::{
    Buffer as BufferCoords, Clock, Logical, Monotonic, Point, Rectangle, Serial, Size, Transform,
};
use smithay::wayland::buffer::BufferHandler;
use smithay::wayland::compositor::{self, get_parent, RectangleKind};
use smithay::wayland::compositor::{
    with_states, CompositorState, SubsurfaceCachedState, SurfaceAttributes,
};
use smithay::wayland::cursor_shape::CursorShapeManagerState;
use smithay::wayland::dmabuf::DmabufState;
use smithay::wayland::fractional_scale::FractionalScaleManagerState;
use smithay::wayland::idle_inhibit::{IdleInhibitHandler, IdleInhibitManagerState};
use smithay::wayland::idle_notify::{IdleNotifierHandler, IdleNotifierState};
use smithay::wayland::input_method::InputMethodManagerState;
use smithay::wayland::output::OutputHandler;
use smithay::wayland::pointer_constraints::PointerConstraintsState;
use smithay::wayland::pointer_gestures::PointerGesturesState;
use smithay::wayland::relative_pointer::RelativePointerManagerState;
use smithay::wayland::seat::WaylandFocus;
use smithay::wayland::selection::data_device::{
    set_data_device_focus, DataDeviceHandler, DataDeviceState, WaylandDndGrabHandler,
};
use smithay::wayland::selection::primary_selection::{
    set_primary_focus, PrimarySelectionHandler, PrimarySelectionState,
};
use smithay::wayland::selection::wlr_data_control::{DataControlHandler, DataControlState};
use smithay::wayland::selection::{SelectionHandler, SelectionSource, SelectionTarget};
use smithay::wayland::shell::xdg::decoration::XdgDecorationState;
use smithay::wayland::shell::xdg::dialog::XdgDialogState;
use smithay::wayland::shell::xdg::{PopupSurface, ToplevelSurface, XdgShellState};
use smithay::wayland::shm::{ShmHandler, ShmState};
use smithay::wayland::socket::ListeningSocketSource;
use smithay::wayland::text_input::{TextInputManagerState, TextInputSeat};
use smithay::wayland::viewporter::{ViewportCachedState, ViewporterState};
use smithay::wayland::virtual_keyboard::VirtualKeyboardManagerState;
use smithay::wayland::xdg_activation::{
    XdgActivationState, XdgActivationToken, XdgActivationTokenData,
};
use smithay::wayland::xwayland_shell::{self};
use smithay::xwayland::X11Surface;
use tracing::{info, warn};
use xkbcommon::xkb::Keycode;

use crate::cursor::{CursorState, CursorStateInner};
use crate::flutter_engine::view::OutputViewIdWrapper;
use crate::flutter_engine::wayland_messages::{SubsurfaceMessage, SurfaceMessage, SurfaceRole};
use crate::flutter_engine::FlutterEngine;
use crate::focus::{KeyboardFocusTarget, PointerFocusTarget};
use crate::keyboard::key_repeater::KeyRepeater;
use crate::keyboard::{handle_keyboard_event, swap_super_key, VeshellKeyEvent};
use crate::meta_window_state::floating_move::{FloatingMove, FloatingResize};
use crate::meta_window_state::meta_window::MetaWindowPatch;
use crate::meta_window_state::MetaWindowState;
use crate::settings::{
    is_valid_environment_variable_name, EnvironmentSettings, MonitorConfiguration, SettingsManager,
    VeshellSettings, CURRENT_DESKTOP, LEGACY_DESKTOP_SESSION,
    SESSION_DERIVED_ENVIRONMENT_VARIABLES,
};
use crate::texture_swap_chain::TextureSwapChain;
use crate::wayland::wayland::{get_direct_subsurfaces, get_surface_id};
use crate::wayland::xwayland::xwayland::{XWaylandRestarts, XWaylandServer, XWaylandState};
use crate::{flutter_engine, Backend, ClientState};

/// The surface that owns an implicit X11 popup drag.
#[derive(Clone, Copy, Debug)]
pub struct PopupPointerGrab {
    pub surface_id: u64,
}

/// What an opening token stands for ([`State::mint_opening_token`]).
pub struct Opening {
    /// The window the user opened something from.
    pub from: String,
    /// The windows there already were.
    pub mapped: HashSet<String>,
    pub minted: Instant,
}

pub struct State<BackendData: Backend + 'static> {
    pub backend_data: Box<BackendData>,
    pub batons: Vec<flutter_engine::Baton>,
    pub clock: Clock<Monotonic>,
    pub compositor_state: CompositorState,
    pub data_control_state: DataControlState,
    pub data_device_state: DataDeviceState,
    pub display_handle: DisplayHandle,
    pub dmabuf_state: Option<DmabufState>,
    pub flutter_engine: Option<Box<FlutterEngine<BackendData>>>,
    pub flutter_sent_keys: HashMap<Keycode, VeshellKeyEvent>,
    /// Flutter's inferred NumLock state.
    ///
    /// Flutter starts with every lock mode disabled and only toggles NumLock on
    /// NumLock key events. Mirror that state here so a lock that was already on
    /// at startup, or an event Flutter never received, can be resynchronized.
    pub flutter_num_lock: bool,
    pub super_key_forwarding: crate::keyboard::SuperKeyForwarding,
    /// Hardware key events waiting for Flutter's answer to the one before.
    pub key_queue: crate::keyboard::KeyQueue,
    /// Keycodes forwarded to the gaming-mode client and still held. Used to
    /// replay the matching releases when gaming mode ends, so the client can't
    /// keep believing the Ctrl of `Ctrl+Esc` (or any other held key) is down.
    pub game_mode_forwarded_keys: HashSet<Keycode>,
    /// Frame pacing of client surfaces by what the shell displays.
    pub surface_pacing: crate::surface_pacing::SurfacePacing,
    pub gl: Option<Gles2>,
    pub imported_dmabufs: Vec<Dmabuf>,
    pub is_next_flutter_frame_scheduled: bool,
    pub keyboard: KeyboardHandle<State<BackendData>>,
    pub key_repeater: KeyRepeater<BackendData>,
    pub loop_handle: LoopHandle<'static, State<BackendData>>,
    pub next_surface_id: u64,
    pub next_texture_id: i64,
    pub next_x11_surface_id: u64,
    pub pointer: PointerHandle<State<BackendData>>,
    pub pointer_frame_pending: bool,
    pub primary_selection_state: PrimarySelectionState,
    /// The MIME types the clipboard is offered as, whoever owns it: it tells
    /// the shell whether there is text to paste.
    pub clipboard_mime_types: Vec<String>,
    /// The same of the primary selection.
    pub primary_mime_types: Vec<String>,
    /// Milliseconds a key must be held before repeating starts. Advertised to
    /// clients (`wl_keyboard.repeat_info`) and used by the shell repeater.
    pub repeat_delay: u64,
    /// Repeat rate in characters per second. Advertised to clients verbatim
    /// and converted into the shell repeater's interval by
    /// [`crate::keyboard::repeat_interval`].
    pub repeat_rate: u64,
    /// Cached `keyboard.superKey` setting. Read on the keyboard hot path,
    /// so it is refreshed by [`Self::apply_veshell_settings`] instead of
    /// re-reading and parsing `settings.json` for every key event.
    pub super_key: crate::settings::SuperKey,
    /// Cached `mouseAndTouchpad.wheelScrollFactor`, clamped to non-negative.
    /// Refreshed by [`Self::apply_veshell_settings`] so scroll events do not
    /// re-read and parse `settings.json`.
    pub wheel_scroll_factor: f64,
    pub touchpad_scroll_factor: f64,
    /// Names of the user's `environment.variables` currently applied to this
    /// process's environment. Kept so a variable removed from the settings can
    /// be unset, and so a no-op change does not trigger a session re-import.
    pub applied_environment_variables: HashSet<String>,
    pub running: Arc<AtomicBool>,
    pub seat: Seat<State<BackendData>>,
    pub seat_state: SeatState<State<BackendData>>,
    pub shm_state: ShmState,
    pub space: Space<Window>,
    pub surface_id_per_texture_id: HashMap<i64, u64>,
    pub surface_id_under_cursor: Option<u64>,
    /// Current pointer target and its render-space origin.
    ///
    /// Flutter is the focus master: `pointer_focus`/`pointer_exit` write this
    /// (plus the explicit gaming-mode takeover). The one native exception is
    /// `update_floating_pointer_basis`, used only while a floating window's
    /// native position is authoritative and the compositor owns the pointer.
    /// Non-floating configure paths must never overwrite the render origin.
    pub pointer_focus: Option<(PointerFocusTarget, Point<f64, Logical>)>,
    /// Explicit pointer-grab owner for an override-redirect X11 popup.
    ///
    /// X11 reports XGrabPointer only implicitly (as a stream of configure
    /// events). The compositor records the grab at ButtonPress and ignores
    /// Flutter hover focus changes until ButtonRelease, so the popup remains
    /// the sole writer of the local pointer basis for the gesture.
    pub popup_pointer_grab: Option<PopupPointerGrab>,
    /// A drag of files out of the shell is carried into a client (see
    /// `files_drag`).
    pub files_drag_active: bool,
    /// Where a locked client asked the cursor to appear once its lock is
    /// released, relative to its surface (see `pointer_constraints`).
    pub cursor_position_hint: Option<(WlSurface, Point<f64, Logical>)>,
    /// An in-progress move of a window owned by a floating tile.
    pub floating_move: Option<FloatingMove>,
    /// An in-progress compositor-owned resize of a floating window.
    pub floating_resize: Option<FloatingResize>,
    /// Touchscreen input (see `crate::touch`).
    pub touch: crate::touch::TouchState,
    pub surfaces: HashMap<u64, WlSurface>,
    pub subsurfaces: HashMap<u64, WlSurface>,
    pub texture_ids_per_surface_id: HashMap<u64, Vec<(i64, Size<i32, BufferCoords>)>>,
    pub texture_swapchains: HashMap<i64, TextureSwapChain>,
    /// Surfaces the shell asked to close: their textures outlive them, so the
    /// shell can still paint the window's last frame while it wraps the tile
    /// back into its placeholder.
    pub surfaces_retaining_textures: HashSet<u64>,
    /// Textures of destroyed surfaces kept for the shell, until it releases
    /// them (`release_texture`) or [RETAINED_TEXTURE_LIFETIME] has passed.
    pub retained_texture_ids: HashSet<i64>,
    /// Where to write the last frame of a displayed window, keyed by the meta
    /// window id. Set by the shell for application tiles (see
    /// `capture::window_preview`); consumed when the window is removed.
    pub window_previews: HashMap<String, crate::capture::window_preview::WindowPreview>,
    /// The preview's video and audio players (see `crate::media_player`).
    pub media_players: crate::media_player::MediaPlayers,
    /// The native Terminal's sessions (see `crate::terminal`).
    pub terminals: crate::terminal::Terminals,
    /// The Browser tiles' web views.
    pub browser: crate::browser::Browser,
    /// The password managers (see `crate::vault`).
    pub vaults: crate::vault::manager::Vaults,
    /// The applications' text field that has the keyboard (see
    /// `crate::text_input`).
    pub text_fields: crate::text_input::TextFields,
    pub wayland_socket_name: Option<String>,
    pub x11_surfaces: HashMap<u64, X11Surface>,
    pub x11_surface_per_wl_surface: HashMap<WlSurface, X11Surface>,
    pub x11_surface_per_x11_window: HashMap<X11Window, X11Surface>,
    pub xdg_activation_state: XdgActivationState,
    /// Exported `xdg-foreign` handles (portal `parent_window` resolution):
    /// each handle maps to the surface that exported it.
    pub xdg_foreign_state: crate::wayland::xdg_foreign::XdgForeignState,
    /// Activation tokens the compositor minted because the user asked for an
    /// application's window: an invoked notification action (mapping to the
    /// meta window the action belongs to) or an activated tray item (no
    /// window: the application picks which one it shows). When a client turns
    /// one of these into an `xdg_activation_v1` request, the window is focused
    /// instead of being read as a demand for attention. Single-use, pruned by
    /// age.
    pub trusted_activation_tokens: HashMap<String, (Option<String>, Instant)>,
    /// Activation tokens the shell asked for to open a file from a window.
    /// Single-use, pruned by age.
    pub opening_tokens: HashMap<String, Opening>,
    pub xdg_dialog_state: XdgDialogState,
    pub xdg_popups: HashMap<u64, PopupSurface>,
    pub xdg_shell_state: XdgShellState,
    pub xdg_toplevels: HashMap<u64, ToplevelSurface>,
    pub meta_window_state: MetaWindowState,
    pub xwayland_shell_state: xwayland_shell::XWaylandShellState,
    pub xwayland_state: Option<XWaylandState>,
    pub xwayland_server: Option<XWaylandServer>,
    pub xwayland_restarts: XWaylandRestarts,
    /// The X display number, known from the moment Xwayland is spawned: its
    /// sockets are bound by then, while [`Self::xwayland_state`] waits for the
    /// server to be ready.
    pub x11_display: Option<u32>,
    pub cursor_state: CursorState,
    pub cursor_image_status: Mutex<CursorImageStatus>,
    pub settings_manager: SettingsManager<BackendData>,
    pub xdg_decoration_state: XdgDecorationState,
    pub fractional_scale_manager_state: FractionalScaleManagerState,
    /// wp_viewporter: lets a client give its surface a logical size apart from
    /// its buffer. Fractional-scale clients (Qt 6, GTK 4, browsers) render at
    /// the preferred scale and declare their logical size with it.
    pub viewporter_state: ViewporterState,
    pub input_devices: HashSet<input::Device>,
    pub output_layout_revision: u64,
    /// The stored monitor location that the live layout's origin stands
    /// for. See `output_layout`.
    pub output_layout_origin: Point<i32, Logical>,
    /// Screensaver: idle stage machine driving the dim overlay and blanking.
    pub idle: crate::idle::IdleState<BackendData>,
    /// Session lock: while set, no input reaches a client. See `crate::lock`.
    pub lock: crate::lock::LockState,
    /// ext-idle-notify-v1: lets clients learn when the user became active.
    pub idle_notifier_state: IdleNotifierState<State<BackendData>>,
    /// idle-inhibit-unstable-v1: clients can suppress idleness from here.
    pub idle_inhibit_manager_state: IdleInhibitManagerState,
    /// Display backlight: the physical brightness the screensaver fades and the
    /// brightness keys drive. Unavailable when no controllable panel exists, in
    /// which case the screensaver keeps the black overlay.
    pub brightness: crate::brightness::Brightness,
    /// Night Light: the outputs' colour temperature, on its schedule or the
    /// Helm toggle. See `crate::night_light`.
    pub night_light: crate::night_light::NightLight,
    /// Gamepads the compositor reads itself (libinput ignores them) and the
    /// buttons it reported to the shell. See `crate::gamepad`.
    pub gamepads: crate::gamepad::GamepadState,
    /// Capture-owned state: the native selection session, the local recording
    /// session, and the channels that carry their worker results back onto the
    /// compositor loop.
    pub capture_state: crate::capture::CaptureState,
    /// Portal-owned state: the backend runtime, the screenshot/pick-color
    /// encode bridge, and the PipeWire producer with its live screen-cast
    /// streams.
    pub portal_state: crate::portal::PortalState,
    /// Notification-owned state: the freedesktop notifications transport
    /// server and the loop-side reply table for accepted calls.
    pub notification_state: crate::notification::NotificationState,

    /// What other applications open in the shell's own ones.
    _open_requests: crate::open_request::OpenRequests,
    pub system_tray_state: crate::system_tray::SystemTrayState,
    /// View (monitor) that received the start of the current pointer gesture
    /// (button-held drag or trackpad pan/zoom scroll). Every later event of
    /// that gesture is pinned to this view so Flutter sees one consistent
    /// `view_id` and coordinate space even if the pointer crosses monitors
    /// mid-gesture. `None` when no gesture is in progress.
    pub pointer_gesture_view_id: Option<i64>,
    /// Finger count of the libinput swipe gesture being forwarded to the
    /// Flutter shell, `None` when no swipe is forwarded. Decided at the begin
    /// event so the shell never sees an update or end without its begin; if
    /// the session state changes mid-gesture (lock, gaming mode, screenshot
    /// selection), the shell gets a cancelled end instead of the remaining
    /// events.
    pub shell_swipe_fingers: Option<u32>,
    /// Where the libinput pinch gesture in progress goes, `None` when it is
    /// not forwarded. Decided at the begin event, like `shell_swipe_fingers`.
    pub pinch_target: Option<crate::input_handling::PinchTarget>,
    /// Desired mirror source (connector name) per monitor, keyed by connector.
    ///
    /// Written from each monitor's `monitor/<connector>.json` when its
    /// configuration is applied; resolved against the live outputs by
    /// [`State::mirror_source`]. Absent means a regular display. See
    /// `docs/specifications/monitor.md`.
    pub mirror_of: HashMap<String, String>,
}

impl<BackendData: Backend + 'static> State<BackendData> {
    pub fn get_new_surface_id(&mut self) -> u64 {
        let surface_id = self.next_surface_id;
        self.next_surface_id += 1;
        surface_id
    }

    pub fn get_new_x11_surface_id(&mut self) -> u64 {
        let x11_surface_id = self.next_x11_surface_id;
        self.next_x11_surface_id += 1;
        x11_surface_id
    }

    pub fn get_new_texture_id(&mut self) -> i64 {
        let texture_id = self.next_texture_id;
        self.next_texture_id += 1;
        texture_id
    }

    /// Makes [texture] the newest frame of the shell's external texture
    /// [texture_id], and tells Flutter.
    pub fn publish_texture(&mut self, texture_id: i64, texture: GlesTexture) {
        self.texture_swapchains
            .entry(texture_id)
            .or_default()
            .commit(texture);
        let _ = self
            .flutter_engine_mut()
            .mark_external_texture_frame_available(texture_id);
    }

    /// Releases the shell's external texture `texture_id`: forgets its
    /// swapchain and unregisters it from Flutter so the engine stops asking for
    /// frames and can free its GPU resources.
    pub fn release_texture_id(&mut self, texture_id: i64) {
        self.texture_swapchains.remove(&texture_id);
        self.surface_id_per_texture_id.remove(&texture_id);
        if let Err(err) = self
            .flutter_engine()
            .unregister_external_texture(texture_id)
        {
            warn!(texture_id, error = %err, "Failed to unregister external texture");
        }
    }

    /// Releases every external texture owned by `surface_id`, used when the
    /// surface is destroyed. The bookkeeping for the surface is forgotten so a
    /// long-lived session cannot accumulate one entry per closed surface.
    ///
    /// The textures of a surface the shell asked to close are kept instead
    /// (its last frame, for the closing animation) until the shell releases
    /// them, or at the latest after [RETAINED_TEXTURE_LIFETIME].
    pub fn release_surface_textures(&mut self, surface_id: u64) {
        let retained = self.surfaces_retaining_textures.remove(&surface_id);
        let Some(texture_ids) = self.texture_ids_per_surface_id.remove(&surface_id) else {
            return;
        };
        if !retained {
            for (texture_id, _) in texture_ids {
                self.release_texture_id(texture_id);
            }
            return;
        }
        self.retain_textures(texture_ids.into_iter().map(|(id, _)| id).collect());
    }

    /// Keeps [texture_ids] registered for the shell until it releases them
    /// (`release_texture`), or at the latest after [RETAINED_TEXTURE_LIFETIME].
    pub fn retain_textures(&mut self, texture_ids: Vec<i64>) {
        self.retained_texture_ids
            .extend(texture_ids.iter().copied());
        let _ = self.loop_handle.insert_source(
            Timer::from_duration(RETAINED_TEXTURE_LIFETIME),
            move |_, _, state| {
                for texture_id in &texture_ids {
                    state.release_retained_texture(*texture_id);
                }
                TimeoutAction::Drop
            },
        );
    }

    /// Releases a texture kept after its surface was destroyed; any other
    /// texture is left alone (the shell cannot release a live surface's).
    pub fn release_retained_texture(&mut self, texture_id: i64) {
        if self.retained_texture_ids.remove(&texture_id) {
            self.release_texture_id(texture_id);
        }
    }

    pub fn release_all_keys(&mut self) {
        let keyboard = self.keyboard.clone();
        for mut key_code in keyboard.pressed_keys() {
            key_code = swap_super_key(self, key_code);
            // Focus loss is not a user key-up gesture, but Flutter still needs its key state cleared.
            handle_keyboard_event::<BackendData>(
                self,
                key_code,
                KeyState::Released,
                InputTime::now(),
                true,
            );
        }
    }

    pub fn frame_timestamp_millis(&self) -> u32 {
        self.clock.now().as_millis()
    }

    /// Ask the backend to composite the current state on the next idle.
    ///
    /// Rendering is on demand — a Flutter present, a client commit or input
    /// schedules one — instead of the vsync tick rendering every retrace.
    pub fn request_render(&mut self) {
        let request = self.idle.render_request();
        request(self);
    }

    /// Tells the shell the display brightness changed: the Helm's slider
    /// follows it, and a change from the brightness keys (the hardware keys
    /// owned by the compositor, or the shell's own `adjust_brightness`
    /// request) shows the brightness OSD. Without a controllable backlight
    /// only the shell's startup sync is answered, with `available: false`, so
    /// the Helm hides the slider.
    pub fn notify_brightness_changed(&mut self, source: BrightnessChangeSource) {
        let available = self.brightness.is_available();
        if !available && source != BrightnessChangeSource::Sync {
            return;
        }
        let fraction = self.brightness.user_fraction();
        let platform_method_channel = &mut self.flutter_engine_mut().platform_method_channel;
        platform_method_channel.invoke_method(
            "brightness_changed",
            Some(Box::new(serde_json::json!({
                "fraction": fraction,
                "available": available,
                "source": source,
            }))),
            None,
        );
    }
}

/// What changed the display brightness, so the shell knows whether to show the
/// brightness OSD.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub enum BrightnessChangeSource {
    /// A brightness key or hotkey: shows the OSD.
    Keys,
    /// The Helm's slider, which shows the level itself.
    Helm,
    /// The current level, sent when the shell starts.
    Sync,
}

impl<BackendData: Backend + 'static> DndGrabHandler for State<BackendData> {}

/// The configured mouse-wheel scroll factor, clamped to non-negative.
///
/// `1.0` is neutral; the shell turns it into logical pixels per detent and
/// forwards it to clients. A zero factor is allowed but stops wheel scrolling.
fn effective_wheel_scroll_factor(settings: &VeshellSettings) -> f64 {
    settings.mouse_and_touchpad.wheel_scroll_factor.max(0.0)
}

/// The configured touchpad scroll factor, clamped to non-negative.
fn effective_touchpad_scroll_factor(settings: &VeshellSettings) -> f64 {
    settings.mouse_and_touchpad.touchpad_scroll_factor.max(0.0)
}

/// Applies the user's `environment.variables` to this process's environment.
///
/// Processes the compositor spawns inherit them, and the caller is expected to
/// forward them to the session (systemd user manager + D-Bus) when this returns
/// [`Some`]. `applied` tracks the names set by the previous call so a removed
/// variable can be unset.
///
/// Returns `None` when nothing changed — a no-op change must not trigger a
/// redundant session import — otherwise `Some(removed)`, the names that
/// disappeared and should also be unset from the session.
///
/// Session-derived variables the compositor owns are ignored (see
/// [`SESSION_DERIVED_ENVIRONMENT_VARIABLES`]), and a removed override of a
/// built-in variable is restored to its default rather than unset. Malformed
/// names are skipped: the shell's editor rejects them, but a hand-edited
/// `settings.json` can still contain them.
fn apply_environment_variables(
    settings: &EnvironmentSettings,
    applied: &mut HashSet<String>,
) -> Option<Vec<String>> {
    let mut changed = false;

    for (name, value) in &settings.variables {
        if !is_valid_environment_variable_name(name)
            || SESSION_DERIVED_ENVIRONMENT_VARIABLES.contains(&name.as_str())
        {
            continue;
        }
        if std::env::var(name).ok().as_deref() != Some(value.as_str()) {
            std::env::set_var(name, value);
            changed = true;
        }
    }

    let next: HashSet<String> = settings
        .variable_names()
        .filter(|name| !SESSION_DERIVED_ENVIRONMENT_VARIABLES.contains(name))
        .map(str::to_owned)
        .collect();
    let removed: Vec<String> = applied.difference(&next).cloned().collect();
    for name in &removed {
        restore_or_unset(name);
        changed = true;
    }
    *applied = next;

    changed.then_some(removed)
}

/// The `PATH` the compositor was started with.
///
/// Unlike the built-in defaults, `PATH` has no fixed value to restore: it is
/// inherited from whatever started the compositor (a login shell during
/// development, the session wrapper in an installed session). Remembering it
/// lets a removed `PATH` override restore the inherited value instead of
/// leaving the compositor and its children without a usable `PATH`.
static INITIAL_PATH: OnceLock<Option<std::ffi::OsString>> = OnceLock::new();

/// Restores a removed user override to the compositor's built-in default, or
/// unsets it when it is not a built-in variable.
///
/// Without this, removing an override of e.g. `QT_QPA_PLATFORM` would leave the
/// compositor's children and the session without the built-in value.
fn restore_or_unset(name: &str) {
    if name == "PATH" {
        if let Some(initial) = INITIAL_PATH.get() {
            match initial {
                Some(path) => std::env::set_var("PATH", path),
                None => std::env::remove_var("PATH"),
            }
        }
        return;
    }
    match BUILTIN_ENVIRONMENT_DEFAULTS
        .iter()
        .find(|(key, _)| *key == name)
    {
        Some((_, value)) => std::env::set_var(name, value),
        None => std::env::remove_var(name),
    }
}

/// How long the textures of a surface the shell closed are kept after it is
/// destroyed, should the shell never release them: well past its closing
/// animation.
pub const RETAINED_TEXTURE_LIFETIME: std::time::Duration = std::time::Duration::from_secs(5);

/// The built-in non-session variables [`State::new`] sets and the shell's
/// launch environment carries, restored when a user override is removed.
/// `WAYLAND_DISPLAY` and `DISPLAY` are excluded: they are session-derived and
/// never user-overridable.
///
/// The toolkit backends prefer Wayland but keep X11 as a fallback: an
/// application built only for X11 (such as Emacs with the GTK X toolkit, as
/// opposed to its pgtk build) asks GDK or Qt for an X display, which a
/// Wayland-only `GDK_BACKEND`/`QT_QPA_PLATFORM` refuses ("cannot open display")
/// even though Xwayland is running.
pub const BUILTIN_ENVIRONMENT_DEFAULTS: [(&str, &str); 5] = [
    // The current desktop for xdg-desktop-portal, and the legacy
    // desktop-session hint Electron needs to select libsecret.
    ("XDG_CURRENT_DESKTOP", CURRENT_DESKTOP),
    ("DESKTOP_SESSION", LEGACY_DESKTOP_SESSION),
    // The session type xdg-autostart and Qt applications read.
    ("XDG_SESSION_TYPE", "wayland"),
    ("GDK_BACKEND", "wayland,x11"),
    ("QT_QPA_PLATFORM", "wayland;xcb"),
];

impl<BackendData: Backend + 'static> State<BackendData> {
    pub fn flutter_engine(&self) -> &FlutterEngine<BackendData> {
        self.flutter_engine.as_ref().unwrap()
    }
    pub fn flutter_engine_mut(&mut self) -> &mut FlutterEngine<BackendData> {
        self.flutter_engine.as_mut().unwrap()
    }

    /// The session is ending, the event loop has stopped: what the native
    /// applications keep is written down now, before the teardown, which
    /// may not finish (see `arm_shutdown_watchdog`). Every backend calls it.
    pub fn before_shutdown(&mut self) {
        // The terminals reopen on what they show now.
        crate::terminal::save_all(self);
    }
}

// Smithay 0.7 centralizes protocol delegation through Dispatch2.
delegate_dispatch2!(@<BackendData: Backend + 'static> State<BackendData>);

impl<BackendData: Backend + 'static> State<BackendData> {
    pub fn new(
        display: Display<State<BackendData>>,
        loop_handle: LoopHandle<'static, State<BackendData>>,
        backend_data: BackendData,
        dmabuf_state: Option<DmabufState>,
        settings_manager: SettingsManager<BackendData>,
    ) -> State<BackendData> {
        let display_handle = display.handle();
        let clock = Clock::new();
        let compositor_state = CompositorState::new::<Self>(&display_handle);
        let xdg_shell_state = XdgShellState::new_with_capabilities::<Self>(
            &display_handle,
            [WmCapabilities::Fullscreen],
        );
        let shm_state = ShmState::new::<Self>(&display_handle, vec![]);

        // init input
        let mut seat_state = SeatState::new();
        let seat_name = backend_data.seat_name();
        let mut seat = seat_state.new_wl_seat(&display_handle, seat_name.clone());

        let settings = settings_manager.get_settings();
        crate::gles_framebuffer_importer::set_antialiasing(settings.display.antialiasing);

        // Delay before a held key starts repeating (ms), and the rate of the
        // repeat in characters per second. Both are advertised to clients via
        // `wl_keyboard.repeat_info`; the rate is also converted into the shell
        // repeater's interval. The defaults (500 ms / 30 cps) are configured in
        // `KeyboardSettings` and the shipped settings file.
        let repeat_delay: u64 = settings.keyboard.repeat_delay_ms;
        let repeat_rate: u64 = settings.keyboard.effective_repeat_rate();
        let keyboard = seat
            .add_keyboard(
                settings.keyboard.xkb_config(),
                repeat_delay as i32,
                repeat_rate as i32,
            )
            .unwrap();

        let pointer = seat.add_pointer();
        // `zwp_text_input_v3`, the compositor its input method: which field
        // has the keyboard, and text inserted whole (see `crate::text_input`).
        TextInputManagerState::new::<Self>(&display_handle);
        seat.text_input().set_compositor_input_method(true);
        // `zwp_input_method_v2`, and the virtual keyboard it types the keys it
        // lets through with: IBus's or fcitx5's, which the fields' text then
        // goes through (see `crate::input_method`).
        let handle = display_handle.clone();
        InputMethodManagerState::new::<Self, _>(&display_handle, move |client| {
            crate::input_method::is_input_method(&handle, client)
        });
        let handle = display_handle.clone();
        VirtualKeyboardManagerState::new::<Self, _>(&display_handle, move |client| {
            crate::input_method::is_input_method(&handle, client)
        });
        // Expose global only if backend supports relative motion events
        if BackendData::HAS_RELATIVE_MOTION {
            RelativePointerManagerState::new::<Self>(&display_handle);
        }
        // Pointer lock and confinement (see `pointer_constraints`).
        PointerConstraintsState::new::<Self>(&display_handle);
        // Swipe, pinch and hold gestures for clients (pinch-to-zoom).
        PointerGesturesState::new::<Self>(&display_handle);

        let data_device_state = DataDeviceState::new::<Self>(&display_handle);
        let primary_selection_state = PrimarySelectionState::new::<Self>(&display_handle);
        let data_control_state = DataControlState::new::<Self, _>(
            &display_handle,
            Some(&primary_selection_state),
            |_| true,
        );

        // init wayland clients
        let source = ListeningSocketSource::new_auto().unwrap();
        let socket_name = source.socket_name().to_string_lossy().into_owned();
        loop_handle
            .insert_source(source, |client_stream, _, data| {
                if let Err(err) = data
                    .display_handle
                    .insert_client(client_stream, Arc::new(ClientState::default()))
                {
                    warn!("Error adding wayland client: {}", err);
                };
            })
            .expect("Failed to init wayland socket source");

        info!(name = socket_name, "Listening on wayland socket");
        // Set WAYLAND_DISPLAY for children.

        std::env::set_var("WAYLAND_DISPLAY", socket_name.clone());
        for (name, value) in BUILTIN_ENVIRONMENT_DEFAULTS {
            std::env::set_var(name, value);
        }

        // Remember the `PATH` inherited from whatever started the compositor
        // before user settings can override it, so removing such an override
        // restores the session's `PATH` instead of leaving the compositor
        // without one (see `restore_or_unset`).
        let _ = INITIAL_PATH.set(std::env::var_os("PATH"));

        // Apply the user's environment variables on top of the built-in ones,
        // before the startup session import snapshots this process's
        // environment.
        let mut applied_environment_variables = HashSet::new();
        let _ =
            apply_environment_variables(&settings.environment, &mut applied_environment_variables);

        loop_handle
            .insert_source(
                Generic::new(display, Interest::READ, Mode::Level),
                |_, display, data| {
                    profiling::scope!("dispatch_clients");
                    // Safety: we don't drop the display
                    unsafe {
                        display.get_mut().dispatch_clients(data).unwrap();
                    }
                    Ok(PostAction::Continue)
                },
            )
            .expect("Failed to init wayland server source");

        let key_repeater = KeyRepeater::new(
            loop_handle.clone(),
            |event, data: &mut State<BackendData>| {
                // The repeat timer can fire in the same event-loop turn as the
                // key's release, which `cancel` cannot un-queue. Re-check that
                // the key is still physically held so a fast tap never emits a
                // stray repeat.
                if !data.keyboard.pressed_keys().contains(&event.key_code) {
                    return;
                }
                if let Err(err) = data
                    .flutter_engine
                    .as_mut()
                    .unwrap()
                    .send_key_event(event, true, true)
                {
                    tracing::error!(?err, "Failed to send key repeat to Flutter");
                }
            },
        );

        let xwayland_shell_state = xwayland_shell::XWaylandShellState::new::<Self>(&display_handle);
        let xdg_decoration_state = XdgDecorationState::new::<Self>(&display_handle);
        let xdg_dialog_state = XdgDialogState::new::<Self>(&display_handle);
        let xdg_activation_state = XdgActivationState::new::<Self>(&display_handle);
        crate::wayland::xdg_foreign::XdgForeignState::register::<BackendData>(&display_handle);
        let viewporter_state = ViewporterState::new::<Self>(&display_handle);
        let fractional_scale_manager_state =
            FractionalScaleManagerState::new::<Self>(&display_handle);
        // `wp_cursor_shape_v1`: clients name a shape and the compositor draws it
        // from the configured theme and size (`theme.cursorTheme`/`cursorSize`),
        // so a settings change reaches running clients without a restart. The
        // state only holds the global's id, which lives as long as the display.
        let _ = CursorShapeManagerState::new::<Self>(&display_handle);
        let capture_state = crate::capture::CaptureState::new::<BackendData>(&loop_handle);
        #[cfg(debug_assertions)]
        crate::probe::install::<BackendData>(&loop_handle, &socket_name);
        let portal_state = crate::portal::PortalState::new::<BackendData>(&loop_handle);
        let notification_state =
            crate::notification::NotificationState::new::<BackendData>(&loop_handle);
        let open_requests = crate::open_request::install::<BackendData>(&loop_handle, &socket_name);
        let system_tray_state =
            crate::system_tray::SystemTrayState::new::<BackendData>(&loop_handle);
        let idle_notifier_state =
            IdleNotifierState::<Self>::new(&display_handle, loop_handle.clone());
        let idle_inhibit_manager_state = IdleInhibitManagerState::new::<Self>(&display_handle);
        let brightness =
            crate::brightness::Brightness::new(<BackendData as Backend>::CONTROLS_BACKLIGHT);
        let idle = crate::idle::IdleState::new(
            loop_handle.clone(),
            &settings.idle,
            brightness.is_available(),
        );
        let lock = crate::lock::LockState::new::<BackendData>(&loop_handle);

        let mut state = Self {
            running: Arc::new(AtomicBool::new(true)),
            display_handle,
            loop_handle,
            clock,
            batons: vec![],
            backend_data: Box::new(backend_data),
            surface_id_under_cursor: None,
            is_next_flutter_frame_scheduled: false,
            compositor_state,
            xdg_shell_state,
            shm_state,
            flutter_engine: None,
            flutter_sent_keys: HashMap::new(),
            flutter_num_lock: false,
            super_key_forwarding: Default::default(),
            key_queue: Default::default(),
            game_mode_forwarded_keys: HashSet::new(),
            surface_pacing: Default::default(),
            dmabuf_state,
            seat,
            seat_state,
            data_device_state,
            primary_selection_state,
            clipboard_mime_types: Vec::new(),
            primary_mime_types: Vec::new(),
            data_control_state,
            pointer,
            pointer_frame_pending: false,
            keyboard,
            repeat_delay,
            repeat_rate,
            super_key: settings.keyboard.super_key,
            wheel_scroll_factor: effective_wheel_scroll_factor(&settings),
            touchpad_scroll_factor: effective_touchpad_scroll_factor(&settings),
            applied_environment_variables,
            key_repeater,
            wayland_socket_name: Some(socket_name),
            next_surface_id: 1,
            next_x11_surface_id: 1,
            next_texture_id: 1,
            imported_dmabufs: Vec::new(),
            gl: None,
            surfaces: HashMap::new(),
            subsurfaces: HashMap::new(),
            xdg_toplevels: HashMap::new(),
            xdg_popups: HashMap::new(),
            xdg_dialog_state,
            xdg_activation_state,
            xdg_foreign_state: crate::wayland::xdg_foreign::XdgForeignState::new(),
            trusted_activation_tokens: HashMap::new(),
            opening_tokens: HashMap::new(),
            meta_window_state: MetaWindowState::new(),
            x11_surfaces: HashMap::new(),
            x11_surface_per_x11_window: HashMap::new(),
            x11_surface_per_wl_surface: HashMap::new(),
            texture_ids_per_surface_id: HashMap::new(),
            surface_id_per_texture_id: HashMap::new(),
            texture_swapchains: HashMap::new(),
            surfaces_retaining_textures: HashSet::new(),
            retained_texture_ids: HashSet::new(),
            window_previews: HashMap::new(),
            media_players: Default::default(),
            terminals: Default::default(),
            browser: Default::default(),
            vaults: Default::default(),
            text_fields: Default::default(),
            xwayland_shell_state,
            xwayland_state: None,
            xwayland_server: None,
            xwayland_restarts: XWaylandRestarts::default(),
            x11_display: None,
            space: Space::default(),
            pointer_focus: None,
            popup_pointer_grab: None,
            files_drag_active: false,
            cursor_position_hint: None,
            floating_move: None,
            floating_resize: None,
            touch: Default::default(),
            cursor_state: CursorState::new(CursorStateInner::new(
                &settings.theme.cursor_theme,
                settings.theme.cursor_size,
            )),
            cursor_image_status: Mutex::new(CursorImageStatus::default_named()),
            settings_manager,
            xdg_decoration_state,
            fractional_scale_manager_state,
            viewporter_state,
            input_devices: HashSet::new(),
            output_layout_revision: 0,
            output_layout_origin: Point::from((0, 0)),
            capture_state,
            portal_state,
            notification_state,
            _open_requests: open_requests,
            system_tray_state,
            pointer_gesture_view_id: None,
            shell_swipe_fingers: None,
            pinch_target: None,
            mirror_of: HashMap::new(),
            idle,
            lock,
            idle_notifier_state,
            idle_inhibit_manager_state,
            brightness,
            night_light: {
                let (date, minute) = crate::night_light::local_now();
                crate::night_light::NightLight::new(&settings.display.night_light, date, minute)
            },
            gamepads: Default::default(),
        };
        // Start watching for idleness right away.
        state.idle.arm_activity_timers();
        crate::night_light::init(&mut state);
        state
    }

    /// Mints a trusted activation token and records the meta window it was
    /// minted for, if any. The returned string is what the client receives
    /// over D-Bus (the notification `ActivationToken` signal, the tray item's
    /// `ProvideXdgActivationToken`) and hands back through `xdg_activation_v1`.
    pub fn mint_trusted_activation_token(&mut self, meta_window_id: Option<&str>) -> String {
        self.prune_trusted_activation_tokens();
        let token = self
            .xdg_activation_state
            .create_external_token(None)
            .0
            .as_str()
            .to_owned();
        self.trusted_activation_tokens.insert(
            token.clone(),
            (meta_window_id.map(str::to_owned), Instant::now()),
        );
        token
    }

    /// Consumes the trusted activation token `token`, returning the meta
    /// window it was minted for (`Some(None)` when it was minted for no
    /// particular window). `None` when the token is not one of ours (a
    /// client-created activation), which keeps the ordinary activation path.
    pub fn take_trusted_activation_token(&mut self, token: &str) -> Option<Option<String>> {
        self.trusted_activation_tokens
            .remove(token)
            .map(|(meta_window_id, _)| meta_window_id)
    }

    /// Mints an activation token for what the user opens from `meta_window_id`
    /// (a downloaded file): the window an application opens with it is opened
    /// from that one. Handed to the application in its environment.
    pub fn mint_opening_token(&mut self, meta_window_id: &str) -> Option<String> {
        // An application may take a while to start.
        const TOKEN_TTL: Duration = Duration::from_secs(60);
        let stale: Vec<String> = self
            .opening_tokens
            .iter()
            .filter(|(_, opening)| opening.minted.elapsed() > TOKEN_TTL)
            .map(|(token, _)| token.clone())
            .collect();
        for token in stale {
            self.take_opening_token(&token);
            self.xdg_activation_state
                .remove_token(&XdgActivationToken::from(token));
        }

        let surface_id = self
            .meta_window_state
            .meta_windows
            .get(meta_window_id)?
            .surface_id;
        let surface = self.surfaces.get(&surface_id)?.clone();
        let data = XdgActivationTokenData {
            surface: Some(surface),
            ..Default::default()
        };
        let token = self
            .xdg_activation_state
            .create_external_token(Some(data))
            .0
            .as_str()
            .to_owned();
        let mapped = self
            .meta_window_state
            .meta_windows
            .values()
            .filter(|window| window.mapped)
            .map(|window| window.id.clone())
            .collect();
        self.opening_tokens.insert(
            token.clone(),
            Opening {
                from: meta_window_id.to_owned(),
                mapped,
                minted: Instant::now(),
            },
        );
        Some(token)
    }

    pub fn take_opening_token(&mut self, token: &str) -> Option<Opening> {
        self.opening_tokens.remove(token)
    }

    /// The window the first one of process `pid` is opened from, when the
    /// process was started with an opening token and never activates its
    /// window with it (many X11 applications, or toolkits that ignore it).
    pub fn opener_of_process(&mut self, pid: i32) -> Option<String> {
        if self.opening_tokens.is_empty() {
            return None;
        }
        let token = crate::meta_window_state::process_info::activation_token(pid)?;
        let opening = self.take_opening_token(&token)?;
        self.xdg_activation_state
            .remove_token(&XdgActivationToken::from(token));
        Some(opening.from)
    }

    /// Drops trusted activation tokens that were minted but never used, so a
    /// client that ignores them cannot leak tokens forever.
    fn prune_trusted_activation_tokens(&mut self) {
        // A client normally activates within milliseconds of the signal.
        const TOKEN_TTL: Duration = Duration::from_secs(30);
        let stale: Vec<String> = self
            .trusted_activation_tokens
            .iter()
            .filter(|(_, (_, minted))| minted.elapsed() > TOKEN_TTL)
            .map(|(token, _)| token.clone())
            .collect();
        for token in stale {
            self.xdg_activation_state
                .remove_token(&XdgActivationToken::from(token.clone()));
            self.trusted_activation_tokens.remove(&token);
        }
    }

    pub fn change_keyboard_repeat_info(&mut self, repeat_delay: u64, repeat_rate: u64) {
        self.repeat_delay = repeat_delay;
        self.repeat_rate = repeat_rate;
        // Smithay's `change_repeat_info` takes `(rate, delay)` — the protocol
        // order of `wl_keyboard.repeat_info` — not `(delay, rate)`.
        self.keyboard
            .change_repeat_info(repeat_rate as i32, repeat_delay as i32);
    }

    /// Applies the settings the compositor owns.
    ///
    /// Returns [`Some`] with the removed variable names when the user's
    /// [`EnvironmentSettings`] changed this process's environment, so the DRM
    /// backend can re-import it into the session's systemd user manager and
    /// D-Bus activation environment (and unset the removed names from it).
    /// Returns `None` when nothing changed.
    ///
    /// The nested (winit) backend ignores the result: it is not a session
    /// compositor and must not touch the host session's environment.
    pub fn apply_veshell_settings(&mut self, settings: &VeshellSettings) -> Option<Vec<String>> {
        self.super_key = settings.keyboard.super_key;
        if crate::gles_framebuffer_importer::set_antialiasing(settings.display.antialiasing) {
            // The engine renders on demand: show the change now.
            if let Some(flutter_engine) = self.flutter_engine.as_ref() {
                flutter_engine.schedule_frame();
            }
        }
        self.wheel_scroll_factor = effective_wheel_scroll_factor(settings);
        self.touchpad_scroll_factor = effective_touchpad_scroll_factor(settings);
        crate::idle::apply_idle_settings(self, &settings.idle);
        crate::night_light::apply_settings(self, &settings.display.night_light);
        let environment_changed = apply_environment_variables(
            &settings.environment,
            &mut self.applied_environment_variables,
        );
        let keyboard = self.keyboard.clone();
        keyboard
            .set_xkb_config(self, settings.keyboard.xkb_config())
            .unwrap();
        crate::flutter_engine::platform_channel_callbacks::switch_keyboard_layout::notify_keyboard_layout(self);
        self.change_keyboard_repeat_info(
            settings.keyboard.repeat_delay_ms,
            settings.keyboard.effective_repeat_rate(),
        );
        let cursor_changed = self
            .cursor_state
            .lock()
            .unwrap()
            .set_theme(&settings.theme.cursor_theme, settings.theme.cursor_size);
        if cursor_changed {
            self.request_render();
            self.refresh_xwayland_cursor();
            // `XCURSOR_*` changed in the process environment; report it as an
            // environment change (nothing removed) so the session import
            // forwards the new values to services and autostarted apps.
            return environment_changed.or(Some(Vec::new()));
        }
        environment_changed
    }

    pub fn construct_surface_message(&self, surface: &WlSurface) -> SurfaceMessage {
        let surface_id = get_surface_id(surface);
        let role = self.construct_surface_role_message(surface);

        let (buffer_delta, buffer_scale, input_region, viewport) =
            with_states(surface, |surface_data| {
                let mut binding = surface_data.cached_state.get::<SurfaceAttributes>();
                let surface_state = binding.current();
                let buffer_delta = surface_state.buffer_delta;
                let buffer_scale = surface_state.buffer_scale;
                let input_region = surface_state.input_region.clone();
                let mut viewport = surface_data.cached_state.get::<ViewportCachedState>();
                let viewport = viewport.current();
                let viewport = (viewport.size(), viewport.src);
                (buffer_delta, buffer_scale, input_region, viewport)
            });
        let (viewport_size, viewport_source) = viewport;
        // The source is in surface-local coordinates, the buffer divided by
        // its scale; the shell crops the texture, so send buffer pixels.
        let viewport_source = viewport_source.map(|source| {
            let scale = f64::from(buffer_scale.max(1));
            Rectangle::<f64, BufferCoords>::new(
                (source.loc.x * scale, source.loc.y * scale).into(),
                (source.size.w * scale, source.size.h * scale).into(),
            )
        });

        let (texture_id, buffer_size) = self
            .texture_ids_per_surface_id
            .get(&surface_id)
            .and_then(|ids| ids.last().cloned())
            .map(|(id, size)| (id, Some(size)))
            .unwrap_or((0, None));

        // TODO: Serialize all the rectangles instead of merging them into one.
        let input_region = if let Some(input_region) = input_region {
            let mut acc: Option<Rectangle<i32, Logical>> = None;
            for (kind, rect) in input_region.rects {
                if let RectangleKind::Add = kind {
                    if let Some(acc_) = acc {
                        acc = Some(acc_.merge(rect));
                    } else {
                        acc = Some(rect);
                    }
                }
            }
            acc.unwrap_or_default()
        } else {
            // TODO: Account for DPI scaling.
            buffer_size
                .map(|size| Rectangle::new((0, 0).into(), (size.w, size.h).into()))
                .unwrap_or_default()
        };

        let (subsurfaces_below, subsurfaces_above) = get_direct_subsurfaces(surface);

        let message = SurfaceMessage {
            surface_id,
            role,
            texture_id,
            buffer_delta: buffer_delta.map(|delta| delta.into()),
            buffer_size: buffer_size.map(|b| b.into()),
            scale: buffer_scale,
            viewport_size: viewport_size.map(Into::into),
            viewport_source: viewport_source.map(Into::into),
            input_region: input_region.into(),
            subsurfaces_below,
            subsurfaces_above,
        };
        tracing::debug!(
            target: "veshell::geometry",
            surface_id,
            texture_id = message.texture_id,
            buffer_size = ?message.buffer_size,
            buffer_scale = message.scale,
            viewport_size = ?message.viewport_size,
            viewport_source = ?message.viewport_source,
            buffer_delta = ?message.buffer_delta,
            input_region = ?message.input_region,
            "Constructed surface geometry snapshot"
        );
        message
    }

    fn construct_surface_role_message(&self, surface: &WlSurface) -> Option<SurfaceRole> {
        let role = with_states(surface, |surface_data| surface_data.role);
        match role {
            Some(compositor::SUBSURFACE_ROLE) => {
                Self::construct_subsurface_role_message(surface).map(SurfaceRole::Subsurface)
            }
            _ => None,
        }
    }

    /// Builds the role message for a `wl_subsurface`, or `None` when the
    /// surface no longer has a parent.
    ///
    /// Smithay keeps the `subsurface` role on a `wl_surface` after its
    /// `wl_subsurface` is destroyed (it only clears the parent link), so a
    /// surface can report `SUBSURFACE_ROLE` while `get_parent` returns `None`.
    /// That state is reachable from a client commit or a shell reload, and
    /// panicking here would abort the whole compositor, since Wayland request
    /// dispatch cannot unwind. Treat such a surface as roleless instead.
    pub fn construct_subsurface_role_message(surface: &WlSurface) -> Option<SubsurfaceMessage> {
        // `wl_subsurface.set_position` modifies double-buffered state of the
        // *parent* surface, so it takes effect on the parent's commit even when
        // the child is desynchronized and never committed itself. Smithay only
        // moves the child's pending location to `current` on the child's own
        // commit, so read the pending one: the parent-commit recursion below
        // re-emits this message precisely to surface such state.
        let location = with_states(surface, |surface_data| {
            surface_data
                .cached_state
                .get::<SubsurfaceCachedState>()
                .pending()
                .location
        });

        let parent = get_parent(surface)?;

        Some(SubsurfaceMessage {
            position: location.into(),
            parent: get_surface_id(&parent),
        })
    }

    pub fn get_output_by_name(&self, name: &str) -> Option<&Output> {
        self.space.outputs().find(|output| output.name() == name)
    }

    pub fn map_output(&mut self, output: &Output, location: Point<i32, Logical>) {
        self.space.map_output(output, location);
        self.output_layout_changed();
    }

    pub fn unmap_output(&mut self, output: &Output) {
        self.space.unmap_output(output);
        self.output_layout_changed();
    }

    pub fn output_layout_changed(&mut self) {
        self.normalize_output_layout();
        self.space.refresh();
        self.output_layout_revision = self.output_layout_revision.wrapping_add(1);
        // The frozen image no longer describes the layout: abort the
        // capture session instead of producing a broken screenshot.
        crate::capture::cancel_capture_session(self);
    }

    /// Applies a desired [`MonitorConfiguration`] to a live `Output`,
    /// best-effort.
    ///
    /// Requested changes the hardware rejects simply do not happen; the next
    /// `output_layout_changed` publishes the actual state back to Flutter.
    /// Rust's `Output` remains the authoritative *actual* state. See
    /// `docs/specifications/monitor.md` (section "State ownership").
    pub fn apply_monitor_configuration_to_output(
        &mut self,
        output: &Output,
        configuration: MonitorConfiguration,
    ) -> bool {
        let new_mode = if output.current_mode().unwrap() != configuration.mode.into() {
            Some(configuration.mode.into())
        } else {
            None
        };

        let new_scale =
            if output.current_scale().fractional_scale() != configuration.fractionnal_scale {
                Some(Scale::Fractional(configuration.fractionnal_scale))
            } else {
                None
            };

        // The stored location is absolute; the live layout is anchored at the
        // origin (see `output_layout`).
        let desired_location = self.live_output_location(configuration.location.into());
        let new_location = if output.current_location() != desired_location {
            Some(desired_location)
        } else {
            None
        };

        // The transform is only meaningful on backends that apply an output
        // transform; a nested backend keeps its own correction transform.
        let desired_transform = if BackendData::SUPPORTS_OUTPUT_TRANSFORM {
            Transform::from(configuration.transform)
        } else {
            output.current_transform()
        };
        let new_transform = if output.current_transform() != desired_transform {
            Some(desired_transform)
        } else {
            None
        };

        // The desired mirror target is resolved against the live outputs at
        // render and input time; here we only record it and notice the change
        // so the layout is republished.
        let previous_mirror = self.mirror_of.get(&output.name()).cloned();
        let mirror_changed = previous_mirror.as_deref() != configuration.mirror_of.as_deref();
        if mirror_changed {
            match &configuration.mirror_of {
                Some(target) => {
                    self.mirror_of.insert(output.name(), target.clone());
                }
                None => {
                    self.mirror_of.remove(&output.name());
                }
            }
        }

        // if any new apply changes and return true
        if new_mode.is_some()
            || new_scale.is_some()
            || new_location.is_some()
            || new_transform.is_some()
            || mirror_changed
        {
            output.change_current_state(new_mode, new_transform, new_scale, new_location);
            if new_location.is_some() {
                self.space.map_output(output, output.current_location());
            }
            self.output_layout_changed();
            if let Some(mode) = new_mode {
                output.set_preferred(mode);
            }
            // if scale changed update the scale for all MetaWindow displayed on it
            if let Some(scale) = new_scale {
                for meta_window in self
                    .meta_window_state
                    .get_meta_windows_for_output(output.clone())
                {
                    self.patch_meta_window(
                        MetaWindowPatch::UpdateScaleRatio {
                            id: meta_window.clone().id,
                            value: scale.fractional_scale(),
                        },
                        true,
                    );
                }
            }
            // if mode or transform changed update the view size (a quarter
            // turn transposes the output's logical size)
            if let Some(view_id) = output
                .user_data()
                .get::<OutputViewIdWrapper>()
                .map(|wrapper| wrapper.view_id)
            {
                self.flutter_engine
                    .as_mut()
                    .unwrap()
                    .resize_view(view_id, output)
                    .expect("Failed to resize view");
            }

            true
        } else {
            false
        }
    }

    /// Resolves the live monitor that `output` should mirror right now.
    ///
    /// The mirror is one level deep: the target must be connected and must
    /// itself be a regular display (not configured to mirror). Any other
    /// situation — absent target, self target, or a target that is itself a
    /// follower — falls back to `None`, i.e. a regular display. See
    /// `docs/specifications/monitor.md`.
    pub fn mirror_source(&self, output: &Output) -> Option<Output> {
        let target_name = self.mirror_of.get(&output.name())?;
        if target_name == &output.name() || self.mirror_of.contains_key(target_name) {
            return None;
        }
        self.get_output_by_name(target_name).cloned()
    }

    pub fn on_outputs_changed(&mut self) {
        let outputs = self.space.outputs().cloned().collect::<Vec<_>>();
        let revision = self.output_layout_revision;
        for output in &outputs {
            tracing::info!(
                target: "veshell::geometry",
                output = %output.name(),
                output_id = ?output.user_data().get::<OutputViewIdWrapper>().map(|id| id.view_id),
                location = ?output.current_location(),
                size = ?output.current_mode().map(|mode| mode.size),
                scale = output.current_scale().fractional_scale(),
                revision,
                "Publishing output geometry to Flutter"
            );
        }
        self.flutter_engine_mut()
            .monitor_layout_changed(outputs.clone(), revision);
        // Whether any output can show Night Light depends on the outputs.
        crate::night_light::notify(self);

        let highest_scale = outputs
            .iter()
            .map(|output| output.current_scale().fractional_scale())
            .fold(f64::NAN, |acc, x| match acc.partial_cmp(&x) {
                Some(std::cmp::Ordering::Less) | None => x,
                _ => acc,
            });

        let highest_scale = if highest_scale.is_nan() {
            1.0
        } else {
            highest_scale
        };

        self.update_xwayland_scale(highest_scale);
        self.refocus_view_if_gone();
    }
}

impl<BackendData: Backend> BufferHandler for State<BackendData> {
    fn buffer_destroyed(&mut self, _buffer: &wl_buffer::WlBuffer) {}
}

impl<BackendData: Backend> ShmHandler for State<BackendData> {
    fn shm_state(&self) -> &ShmState {
        &self.shm_state
    }
}

/// Required by `wp_cursor_shape_v1`, whose devices can also be created for
/// tablet tools. The compositor exposes no tablet seat, so no tool ever gets
/// focus; the type only satisfies the protocol's bounds.
impl<BackendData: Backend> TabletSeatHandler for State<BackendData> {
    type ToolFocus = WlSurface;
}

impl<BackendData: Backend> SeatHandler for State<BackendData> {
    type KeyboardFocus = KeyboardFocusTarget;
    type PointerFocus = PointerFocusTarget;
    type TouchFocus = PointerFocusTarget;

    fn seat_state(&mut self) -> &mut SeatState<State<BackendData>> {
        &mut self.seat_state
    }

    fn focus_changed(&mut self, seat: &Seat<Self>, target: Option<&KeyboardFocusTarget>) {
        let dh = &self.display_handle;
        let wl_surface = target.and_then(WaylandFocus::wl_surface);
        let client = wl_surface.and_then(|s| dh.get_client(s.id()).ok());
        set_data_device_focus(dh, seat, client.clone());
        set_primary_focus(dh, seat, client);
        // A pointer constraint only holds while its client has the keyboard.
        let keyboard_focus = target
            .and_then(WaylandFocus::wl_surface)
            .map(|surface| surface.into_owned());
        crate::text_input::focus_changed(self, keyboard_focus.as_ref());
        self.update_pointer_constraint(keyboard_focus);
    }

    fn cursor_image(&mut self, _seat: &Seat<Self>, image: CursorImageStatus) {
        *self.cursor_image_status.lock().unwrap() = image;
        // A named client cursor (cursor-shape protocol) changes without any
        // surface commit, so nothing else would repaint it.
        self.request_render();
    }

    fn led_state_changed(&mut self, _seat: &Seat<Self>, led_state: LedState) {
        self.update_keyboard_leds(led_state);
    }
}

impl<BackendData: Backend> State<BackendData> {
    /// Mirrors the xkb lock state onto the physical keyboard LEDs.
    ///
    /// Besides lighting the LEDs, this tells the keyboard firmware the host's
    /// lock state. Some keyboards pick their layer from it: the Framework
    /// numpad sends its "Num Lock off" layer (backlight controls on `+` and
    /// Enter) until the host reports Num Lock as on.
    pub fn update_keyboard_leds(&mut self, led_state: LedState) {
        let leds = input::Led::from(led_state);
        for mut device in self.input_devices.iter().cloned() {
            if device.has_capability(input::DeviceCapability::Keyboard) {
                device.led_update(leds);
            }
        }
    }
}

impl<BackendData: Backend> SelectionHandler for State<BackendData> {
    type SelectionUserData = crate::clipboard::SelectionUserData;

    fn new_selection(
        &mut self,
        ty: SelectionTarget,
        source: Option<SelectionSource>,
        _seat: Seat<Self>,
    ) {
        let mime_types = source
            .as_ref()
            .map(SelectionSource::mime_types)
            .unwrap_or_default();
        match ty {
            SelectionTarget::Clipboard => self.clipboard_mime_types = mime_types,
            SelectionTarget::Primary => self.primary_mime_types = mime_types,
        }
        if let Some(xwm) = self
            .xwayland_state
            .as_mut()
            .and_then(|state| state.xwm.as_mut())
        {
            if let Err(err) = xwm.new_selection(ty, source.map(|source| source.mime_types())) {
                warn!(?err, ?ty, "Failed to set Xwayland selection");
            }
        }
    }

    fn send_selection(
        &mut self,
        ty: SelectionTarget,
        mime_type: String,
        fd: OwnedFd,
        _seat: Seat<Self>,
        user_data: &Self::SelectionUserData,
    ) {
        // A payload the compositor owns: serve it, never relay it to Xwayland.
        if let Some(selection) = user_data {
            if !selection.send(&mime_type, fd) {
                warn!(
                    ?mime_type,
                    "A client asked for a type the selection is not offered as"
                );
            }
            return;
        }
        if let Some(xwm) = self
            .xwayland_state
            .as_mut()
            .and_then(|state| state.xwm.as_mut())
        {
            if let Err(err) = xwm.send_selection(ty, mime_type, fd) {
                warn!(?err, "Failed to send primary (X11 -> Wayland)");
            }
        }
    }
}

impl<BackendData: Backend + 'static> WaylandDndGrabHandler for State<BackendData> {
    fn dnd_requested<S: Source>(
        &mut self,
        source: S,
        _icon: Option<WlSurface>,
        seat: Seat<Self>,
        serial: Serial,
        type_: GrabType,
    ) {
        // A client (e.g. a browser starting a tab or file drag) asked to begin
        // a drag in response to the pointer press that installed the implicit
        // click grab. Install a real `DnDGrab` so the drag is actually driven;
        // the trait's default implementation cancels the source and drops the
        // drag on the floor.
        match type_ {
            GrabType::Pointer => {
                let Some(pointer) = seat.get_pointer() else {
                    source.cancel();
                    return;
                };
                let Some(start_data) = pointer.grab_start_data() else {
                    source.cancel();
                    return;
                };
                let grab =
                    DnDGrab::new_pointer(&self.display_handle, start_data, source, seat.clone());
                pointer.set_grab(self, grab, serial, Focus::Keep);
            }
            GrabType::Touch => {
                let Some(touch) = seat.get_touch() else {
                    source.cancel();
                    return;
                };
                let Some(start_data) = touch.grab_start_data() else {
                    source.cancel();
                    return;
                };
                let grab = DnDGrab::new_touch(&self.display_handle, start_data, source, seat);
                touch.set_grab(self, grab, serial);
            }
        }
    }
}

impl<BackendData: Backend> DataDeviceHandler for State<BackendData> {
    fn data_device_state(&mut self) -> &mut DataDeviceState {
        &mut self.data_device_state
    }
}

impl<BackendData: Backend> OutputHandler for State<BackendData> {}

impl<BackendData: Backend> PrimarySelectionHandler for State<BackendData> {
    fn primary_selection_state(&mut self) -> &mut PrimarySelectionState {
        &mut self.primary_selection_state
    }
}
impl<BackendData: Backend> DataControlHandler for State<BackendData> {
    fn data_control_state(&mut self) -> &mut DataControlState {
        &mut self.data_control_state
    }
}

impl<BackendData: Backend> IdleNotifierHandler for State<BackendData> {
    fn idle_notifier_state(&mut self) -> &mut IdleNotifierState<Self> {
        &mut self.idle_notifier_state
    }
}

impl<BackendData: Backend> IdleInhibitHandler for State<BackendData> {
    fn inhibit(&mut self, surface: WlSurface) {
        self.idle.inhibiting_surfaces.push(surface);
        crate::idle::refresh_idle_inhibit(self);
    }

    fn uninhibit(&mut self, surface: WlSurface) {
        self.idle.inhibiting_surfaces.retain(|s| *s != surface);
        crate::idle::refresh_idle_inhibit(self);
    }
}
