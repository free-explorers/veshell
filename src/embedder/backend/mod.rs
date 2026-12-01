use std::os::fd::{AsFd, OwnedFd};
use std::rc::Rc;

use smithay::backend::{
    allocator::{
        dmabuf::{Dmabuf, DmabufAllocator},
        gbm::{GbmAllocator, GbmBufferFlags, GbmDevice},
        Allocator, Fourcc,
    },
    renderer::gles::{GlesRenderer, GlesTexture},
    session::libseat::LibSeatSession,
};
use smithay::reexports::gbm::Modifier;

use crate::flutter_engine::view::ViewSwapchain;
use crate::state::State;

/// Allocates capture-owned dmabufs the primary renderer can render into and
/// a PipeWire consumer can import. Implemented by the backend's GBM device;
/// `None` from [`Backend::capture_dmabuf_setup`] keeps the shared-memory
/// producer path.
pub trait CaptureDmabufAllocator {
    fn allocate(
        &self,
        width: u32,
        height: u32,
        fourcc: Fourcc,
        modifiers: &[Modifier],
    ) -> Result<Dmabuf, String>;
}

impl<A: AsFd + Clone + 'static> CaptureDmabufAllocator for GbmDevice<A> {
    fn allocate(
        &self,
        width: u32,
        height: u32,
        fourcc: Fourcc,
        modifiers: &[Modifier],
    ) -> Result<Dmabuf, String> {
        let mut allocator =
            DmabufAllocator(GbmAllocator::new(self.clone(), GbmBufferFlags::RENDERING));
        allocator
            .create_buffer(width, height, fourcc, modifiers)
            .map_err(|error| format!("{error:?}"))
    }
}

/// Everything the PipeWire producer needs to offer and allocate dmabufs:
/// the allocator plus the renderer-supported `(fourcc, modifier)` list.
#[derive(Clone)]
pub struct CaptureDmabufSetup {
    pub allocator: Rc<dyn CaptureDmabufAllocator>,
    pub formats: Vec<(Fourcc, Modifier)>,
}

pub mod drm_backend;
pub mod gamma;
pub mod render;
pub mod vsync_clock;
pub mod winit;
pub trait Backend {
    const HAS_RELATIVE_MOTION: bool = false;
    /// Whether the compositor flips the Flutter texture vertically when it
    /// imports it.
    ///
    /// Flutter renders with a bottom-left origin, so its texture is upside
    /// down for the compositor. The engine-wide `surface_transformation`
    /// callback cannot express a per-view correction (it receives no view
    /// identifier; see `flutter_engine::callbacks::surface_transformation`),
    /// so backends correct the orientation here instead. This applies once per
    /// view and per render target, and is safe for multi-output setups.
    const FLIP_FLUTTER_TEXTURE: bool = false;
    /// Whether the backend can power outputs down at the KMS level when the
    /// screensaver reaches full dim. Backends without KMS access (nested)
    /// keep rendering the black overlay instead.
    const CAN_BLANK: bool = false;
    /// Whether the compositor drives the panel backlight directly.
    ///
    /// Only the real DRM session does: the nested backend shares the host's
    /// panel and must never dim it behind the host compositor's back.
    const CONTROLS_BACKLIGHT: bool = false;
    /// Only the real seat session (DRM) owns the portal backend name; a
    /// nested or non-session run must not answer portal requests on a
    /// foreign bus.
    const RUNS_PORTAL_BACKEND: bool = false;
    /// Whether this run owns `org.freedesktop.Notifications`.
    ///
    /// The compositor serves the freedesktop notifications interface and
    /// forwards accepted calls to the shell; the Dart server is gone. Like the
    /// portal backend, only the real seat session owns the name, so a nested or
    /// non-session run does not contend for it on a foreign bus.
    const RUNS_NOTIFICATION_SERVER: bool = false;
    /// Whether this run owns `org.kde.StatusNotifierWatcher`, the system
    /// tray's registry. Like the notification server, only the real seat
    /// session owns the name, so a nested run does not take over the tray of
    /// the desktop it runs in.
    const RUNS_SYSTEM_TRAY_WATCHER: bool = false;
    /// Whether the backend applies the user-facing monitor transform as an
    /// output transform. The nested backend pins a `Flipped180` correction, so
    /// it must not have it overwritten by the (normal by default) setting.
    const SUPPORTS_OUTPUT_TRANSFORM: bool = false;

    fn seat_name(&self) -> String;

    /// Night Light: scale each output's red, green and blue by `gains` (each
    /// in `[0, 1]`, `[1, 1, 1]` restores the output) in its colour lookup
    /// table, so every plane, the cursor and directly scanned-out buffers are
    /// covered at no per-frame cost. Only the DRM backend owns the outputs'
    /// tables; a nested backend must never tint its host, so the default does
    /// nothing.
    fn set_color_gains(&mut self, _gains: [f64; 3]) {}

    /// Whether any output can show [`Self::set_color_gains`]. The shell hides
    /// Night Light when none can.
    fn color_gains_supported(&self) -> bool {
        false
    }

    fn get_session(&self) -> LibSeatSession;

    /// Switches to virtual terminal `vt` (Ctrl+Alt+Fn).
    fn switch_vt(state: &mut State<Self>, vt: i32)
    where
        Self: Sized + 'static,
    {
        use smithay::backend::session::Session;
        if let Err(err) = state.backend_data.get_session().change_vt(vt) {
            tracing::error!(?err, "Failed switching virtual terminal.");
        }
    }

    /// Opens an evdev node the compositor reads itself (a gamepad: libinput
    /// does not handle them), read-only and non-blocking.
    ///
    /// A nested run opens it directly: the session's `uaccess` ACL makes the
    /// user's joysticks readable. The DRM backend goes through the seat
    /// session, which revokes the fd when the session is paused.
    fn open_input_device(&mut self, path: &std::path::Path) -> std::io::Result<OwnedFd> {
        use std::os::unix::fs::OpenOptionsExt;
        let file = std::fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NONBLOCK | libc::O_CLOEXEC)
            .open(path)?;
        Ok(file.into())
    }

    /// Closes a device opened by [`Backend::open_input_device`].
    fn close_input_device(&mut self, fd: OwnedFd) {
        drop(fd);
    }

    /// Whether the seat session currently owns the input devices. A nested
    /// run always does; a DRM session does not while switched away.
    fn input_session_active(&self) -> bool {
        true
    }

    fn with_primary_renderer_mut<T>(&mut self, f: impl FnOnce(&mut GlesRenderer) -> T)
        -> Option<T>;

    fn new_swapchain(&mut self, width: u32, height: u32) -> ViewSwapchain;

    /// Allocates one GL texture for the software fallback path.
    ///
    /// Returned by backends whose EGL stack cannot provide dmabuf-backed
    /// Flutter frames (software EGL in a VM, or a nested run without a DRM
    /// render node). The default keeps backends that always have dmabufs
    /// unchanged.
    fn new_texture(&mut self, _width: u32, _height: u32) -> Option<GlesTexture> {
        None
    }

    /// The dmabuf allocator and the renderer-supported `(fourcc, modifier)`
    /// list for the PipeWire producer, or `None` when the backend cannot
    /// render into and export dmabufs (the producer then stays on shared
    /// memory).
    fn capture_dmabuf_setup(&mut self) -> Option<CaptureDmabufSetup>;

    /// Enable or disable adaptive sync (VRR) on the named output.
    ///
    /// Called when a window enters or leaves gaming mode so the game can pace
    /// the panel itself instead of the compositor's fixed cadence. Backends
    /// without KMS access ignore it. The DRM backend only toggles it when the
    /// connector supports it without a modeset, so it can never flicker the
    /// output.
    fn set_output_vrr(state: &mut State<Self>, output_name: &str, enabled: bool)
    where
        Self: Sized + 'static,
    {
        let _ = (state, output_name, enabled);
    }
}
