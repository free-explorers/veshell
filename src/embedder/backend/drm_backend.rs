use std::collections::{HashMap, HashSet};
use std::ffi::{c_char, CStr};
use std::fs::File;
use std::io::{ErrorKind, Write};
use std::os::fd::FromRawFd;

use std::path::Path;
use std::process::Command;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use sd_notify::NotifyState;
use serde_json::json;
use smithay::backend::allocator::dmabuf::{AnyError, Dmabuf, DmabufAllocator};
use smithay::backend::allocator::format::FormatSet;
use smithay::backend::allocator::gbm::GbmDevice;
use smithay::backend::allocator::gbm::{GbmAllocator, GbmBufferFlags};
use smithay::backend::allocator::{Allocator, Fourcc, Swapchain};
use smithay::backend::drm::compositor::{DrmCompositor, FrameFlags, PrimaryPlaneElement};
use smithay::backend::drm::exporter::gbm::GbmFramebufferExporter;
use smithay::backend::drm::DrmEventTime;
use smithay::backend::drm::{
    CreateDrmNodeError, DrmDevice, DrmDeviceFd, DrmError, DrmEvent, DrmEventMetadata, DrmNode,
    NodeType, VrrSupport,
};
use smithay::backend::egl::context::ContextPriority;
use smithay::backend::egl::{EGLDevice, EGLDisplay};
use smithay::backend::input::{
    AbsolutePositionEvent, Event, GestureBeginEvent, GestureEndEvent, InputEvent, KeyboardKeyEvent,
    TouchEvent,
};
use smithay::backend::libinput::{LibinputInputBackend, LibinputSessionInterface};
use smithay::backend::renderer::element::texture::TextureRenderElement;
use smithay::backend::renderer::gles::ffi::{self, Gles2};
use smithay::backend::renderer::gles::{GlesError, GlesFrame, GlesRenderer, GlesTexture};
use smithay::backend::renderer::multigpu::gbm::GbmGlesBackend;
use smithay::backend::renderer::multigpu::{Error as MultiError, GpuManager, MultiRenderer};
use smithay::backend::renderer::{
    ImportAll, ImportDma, ImportEgl, Offscreen, Renderer, RendererSuper,
};
use smithay::backend::session::libseat::LibSeatSession;
use smithay::backend::session::{libseat, Event as SessionEvent, Session};
use smithay::backend::udev::{all_gpus, primary_gpu, UdevBackend, UdevEvent};
use smithay::backend::{egl, SwapBuffersError};
use smithay::desktop::utils::OutputPresentationFeedback;
use smithay::input::pointer::CursorImageStatus;
use smithay::output::{Mode, Scale};
use smithay::output::{Output, PhysicalProperties};
use smithay::reexports::calloop::channel::{self, Event as CalloopEvent};
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::calloop::RegistrationToken;
use smithay::reexports::calloop::{EventLoop, LoopHandle};
use smithay::reexports::drm::control::{
    self, connector, crtc, Device as DeviceTrait, ModeFlags, ModeTypeFlags,
};
use smithay::reexports::drm::Device as _;
use smithay::reexports::input::event::gesture::GestureEventCoordinates;
use smithay::reexports::input::{self, Libinput};
use smithay::reexports::rustix::fs::OFlags;
use smithay::reexports::wayland_protocols::wp::linux_dmabuf::zv1::server::zwp_linux_dmabuf_feedback_v1;
use smithay::reexports::wayland_protocols::wp::presentation_time::server::wp_presentation_feedback;
use smithay::reexports::wayland_server::backend::GlobalId;
use smithay::reexports::wayland_server::protocol::wl_shm;
use smithay::reexports::wayland_server::protocol::wl_surface::WlSurface;
use smithay::reexports::wayland_server::Display;
use smithay::reexports::wayland_server::DisplayHandle;
use smithay::utils::{ClockSource, Monotonic};
use smithay::utils::{DeviceFd, IsAlive, Logical, Point, Rectangle, Transform};
use smithay::wayland::compositor::{with_surface_tree_downward, TraversalAction};
use smithay::wayland::dmabuf::{
    DmabufFeedback, DmabufFeedbackBuilder, DmabufGlobal, DmabufHandler, DmabufState,
    ImportNotifier, SurfaceDmabufFeedbackState,
};
use smithay::wayland::drm_lease::DrmLease;
use smithay::wayland::presentation::{
    PresentationFeedbackCachedState, PresentationFeedbackCallback, PresentationState, Refresh,
};
use std::os::fd::OwnedFd;
use tracing::{debug, error, info, warn};

use smithay_drm_extras::display_info;
use smithay_drm_extras::drm_scanner::{DrmScanEvent, DrmScanner};

use super::gamma::{CommitMode, Committed};

use crate::flutter_engine::view::{view_id_for_output, OutputViewIdWrapper, ViewSwapchain};
use crate::flutter_engine::wayland_messages::{
    GestureSwipeBeginEventMessage, GestureSwipeEndEventMessage, GestureSwipeUpdateEventMessage,
};
use crate::flutter_engine::FlutterEngine;
use crate::keyboard::handle_keyboard_event;
use crate::settings::{
    self, AccelerationProfile, ClickMethod, MonitorConfiguration, MouseAndTouchpadSettings,
    TouchpadEnabled,
};
use crate::state;
use crate::{flutter_engine::EmbedderChannels, send_frames_surface_tree, State};

use super::render::{get_render_elements, VeshellRenderer, CLEAR_COLOR};
use super::vsync_clock::{self, VsyncClock};
use super::Backend;
/// The graphics API every GPU is driven through: GBM buffers, GLES rendering.
type GbmGlesApi = GbmGlesBackend<GlesRenderer, DrmDeviceFd>;

/// Composites an output: on the render GPU, then, for an output of another
/// GPU, copied to that GPU (a dmabuf import when the GPUs share a format and
/// modifier, a copy through memory otherwise).
pub type DrmRenderer<'render> = MultiRenderer<'render, 'render, GbmGlesApi, GbmGlesApi>;

impl VeshellRenderer for DrmRenderer<'_> {
    fn as_gles_renderer(&mut self) -> &mut GlesRenderer {
        self.as_mut()
    }

    fn as_gles_frame<'a, 'frame, 'buffer>(
        frame: &'a mut Self::Frame<'frame, 'buffer>,
    ) -> &'a mut GlesFrame<'frame, 'buffer>
    where
        'buffer: 'frame,
        Self: 'frame,
    {
        frame.as_mut()
    }

    fn gles_error(error: GlesError) -> Self::Error {
        MultiError::Render(error)
    }
}

/// Default cap for software (llvmpipe/swrast) composites.
///
/// llvmpipe composites a full output far slower than a GPU, and a virtual
/// display (QXL) can complete page flips faster than the panel refresh, which
/// lets the flip-driven loop free-run at full raster speed. 30 fps keeps the
/// desktop responsive while cutting the full-output composite cost roughly by
/// the ratio to the achieved rate. `VESHELL_SOFTWARE_FPS` overrides it.
const DEFAULT_SOFTWARE_FPS: u64 = 30;

/// `VESHELL_SOFTWARE_FPS` clamped to a sane range, or the default.
fn software_frame_interval() -> Duration {
    let fps = std::env::var("VESHELL_SOFTWARE_FPS")
        .ok()
        .and_then(|value| value.parse::<u64>().ok())
        .filter(|fps| (1..=240).contains(fps))
        .unwrap_or(DEFAULT_SOFTWARE_FPS);
    Duration::from_millis(1000 / fps)
}

/// Whether the GL renderer is a software rasterizer.
///
/// `GL_RENDERER` is authoritative: llvmpipe, softpipe and swrast are Mesa's
/// software drivers, while hardware drivers report the GPU model. This is
/// deliberately not inferred from a missing DRM render node, which also
/// happens on hardware that lacks `EGL_EXT_device_drm_render_node`.
fn is_software_renderer(renderer: &GlesRenderer) -> bool {
    let context = renderer.egl_context();
    // SAFETY: making the renderer's own context current, then querying a
    // string that stays valid for the lifetime of the context.
    if unsafe { context.make_current() }.is_err() {
        return false;
    }
    let gl = unsafe { Gles2::load_with(|name| egl::get_proc_address(name) as *const _) };
    let name = unsafe { CStr::from_ptr(gl.GetString(ffi::RENDERER) as *const c_char) }
        .to_string_lossy()
        .to_ascii_lowercase();
    name.contains("llvmpipe") || name.contains("softpipe") || name.contains("swrast")
}

pub struct DrmBackend {
    pub session: LibSeatSession,
    /// Every GPU of the seat, by its primary (`card`) node.
    gpus: HashMap<DrmNode, GpuData>,
    /// The render GPU: Flutter renders on it and every output is composited
    /// on it, whatever GPU drives the output. `DRM_DEVICE`, else the GPU
    /// driving the built-in panel, else the boot GPU.
    primary_gpu: DrmNode,
    /// The render GPU's primary (`card`) node, its key in [`Self::gpus`].
    primary_node: DrmNode,
    /// The renderers of every GPU, by render node, and the copies between
    /// them (see [`DrmRenderer`]).
    gpu_manager: GpuManager<GbmGlesApi>,
    /// Fastest-refresh CRTC per DRM node. A node's vblank drives rendering of
    /// that node's surfaces only when it comes from this CRTC.
    highest_hz_crtc: HashMap<DrmNode, (i32, crtc::Handle)>,
    /// Globally fastest `(refresh, node, crtc)`. Because the Flutter context is
    /// shared by all outputs, this single CRTC paces `on_vsync` baton delivery
    /// so Flutter sees exactly one frame callback per frame.
    pacing_crtc: Option<(i32, DrmNode, crtc::Handle)>,
    /// The pacing output's vblanks, from its flips' timestamps: where the
    /// vblanks without a flip fall (see [`VsyncClock`]).
    vsync_clock: VsyncClock,
    /// The timer that delivers the vblanks no flip reports. Unregistered while
    /// nothing waits for a vsync, so an idle desktop does not wake every
    /// refresh (see [`State::on_vsync_timer`]).
    vsync_timer: Option<RegistrationToken>,
    /// Something asked for a frame since the last tick: a render request
    /// (client commit, input, Flutter frame). A tick answers it.
    vsync_wanted: bool,
    /// The vsync timer is running its tick: it decides itself whether it
    /// continues, so [`State::sync_vsync_timer`] leaves it alone meanwhile.
    vsync_timer_firing: bool,
    /// Frame interval applied when the GPU uses software EGL (llvmpipe in a
    /// VM without 3D acceleration). A full software composite is expensive,
    /// and a virtual display can complete page flips faster than the panel,
    /// which would let the flip-driven loop free-run. Composites are capped to
    /// this interval and released by the throttle timer.
    software_frame_interval: Option<Duration>,
    /// Nodes with a composite skipped by the software cap, waiting for the
    /// throttle timer to render the next allowed frame.
    software_throttled_nodes: HashSet<DrmNode>,
    /// The one-shot timer that releases [`Self::software_throttled_nodes`],
    /// and when it fires. Armed only while a composite is held back, so a
    /// hardware session, or an idle software one, never wakes for it.
    software_throttle_timer: Option<(RegistrationToken, Instant)>,
    /// Nodes with a composite already queued on the event loop's idle list.
    /// Every client commit and every pointer event asks for a composite, and a
    /// 1000 Hz mouse would otherwise queue a thousand idle renders a second;
    /// requests are coalesced into the one already pending.
    render_scheduled: HashSet<DrmNode>,
    /// Whether the last vsync tick held Flutter's batons because games cover
    /// every output; only used to log the transitions.
    shell_paused_for_games: bool,
    /// The `wp_presentation` global (presentation-time). Kept alive for the
    /// session; dropping it would remove the global.
    presentation: Option<PresentationState>,
    /// Started with `--session`: the user's login session, the only run that
    /// publishes its environment to the user's shared systemd and D-Bus
    /// activation environments (see [`run_drm_backend`]).
    real_session: bool,
    /// Night Light's per-channel gains, which every output's lookup table
    /// shows (see [`Backend::set_color_gains`]).
    color_gains: [f64; 3],
    /// A VT switch the compositor asked for is under way: the outputs show
    /// neutral tables until the session is paused (see
    /// [`Backend::switch_vt`]).
    gamma_handover: bool,
}

impl DrmBackend {
    /// The gains the lookup tables should show now: Night Light's, or neutral
    /// while a VT switch hands the outputs over.
    fn shown_color_gains(&self) -> [f64; 3] {
        if self.gamma_handover {
            [1.0; 3]
        } else {
            self.color_gains
        }
    }
}

/// How long a requested VT switch keeps the tables neutral without the session
/// being paused (a switch to the current VT is a no-op) before Night Light
/// comes back.
const GAMMA_HANDOVER_TIMEOUT: Duration = Duration::from_secs(2);

/// Screensaver wake hook: re-insert every blanked output into the render loop.
///
/// Also the on-demand render request ([`State::request_render`]): requests for
/// a node that already has a composite queued are folded into it.
fn idle_request_render(state: &mut State<DrmBackend>) {
    // A commit or a Flutter frame waits for its frame callback or its next
    // vsync even when it damages nothing: a tick must follow.
    state.backend_data.vsync_wanted = true;
    state.sync_vsync_timer();
    let nodes: Vec<DrmNode> = state.backend_data.gpus.keys().copied().collect();
    for node in nodes {
        if !state.backend_data.render_scheduled.insert(node) {
            continue;
        }
        state.loop_handle.insert_idle(move |data| {
            data.backend_data.render_scheduled.remove(&node);
            data.render(node, None);
        });
    }
}

/// Screensaver blank hook: put every KMS surface into DPMS-off state. Smithay's
/// clear() disables the active planes/CRTC and clears queued frames; its next
/// queue_frame() re-enables the surface. Frame queueing stops while blanked
/// because `State::render_surface` early-returns.
fn idle_apply_blank(state: &mut State<DrmBackend>) {
    for gpu in state.backend_data.gpus.values_mut() {
        for surface in gpu.surfaces.values_mut() {
            if let Err(err) = surface.compositor.clear() {
                warn!("Failed to blank drm surface: {err:?}");
            }
            // The pending flip is gone with the planes; unblock rendering.
            surface.frame_pending = false;
            for (callback, _) in surface.queued_presentation.drain(..) {
                callback.discarded();
            }
        }
    }
}

/// Writes Night Light's `gains` to `surface`'s lookup table when it does not
/// show them yet. Deferred while a flip is in flight: the flip's vblank calls
/// this again. A [`CommitMode::Flip`] commit is itself a flip in flight, which
/// holds rendering on the output until its vblank.
fn flush_gamma(surface: &mut SurfaceData, gains: [f64; 3], mode: CommitMode) {
    if surface.frame_pending {
        return;
    }
    let Some(table) = surface.gamma.as_mut() else {
        return;
    };
    if !table.needs(gains) {
        return;
    }
    match table.commit(surface.compositor.surface(), gains, mode) {
        Ok(Committed::AtNextVblank) => surface.frame_pending = true,
        Ok(Committed::Shown) => {}
        Err(err) => {
            if table.note_failure(gains) {
                warn!(output = %surface.name, "Failed to write the Night Light table: {err}");
            }
        }
    }
}

/// Puts `surface`'s lookup table back to neutral before the compositor exits,
/// and forgets it.
fn restore_gamma(surface: &mut SurfaceData) {
    let Some(table) = surface.gamma.as_mut() else {
        return;
    };
    if let Err(err) = table.commit(surface.compositor.surface(), [1.0; 3], CommitMode::Blocking) {
        warn!(output = %surface.name, "Failed to restore the colour lookup table: {err}");
    }
    table.invalidate();
}

/// Brings Night Light back after a VT switch that did not happen.
fn end_gamma_handover(state: &mut State<DrmBackend>) {
    let backend = &mut state.backend_data;
    if !std::mem::take(&mut backend.gamma_handover) {
        return;
    }
    let gains = backend.color_gains;
    for gpu in backend.gpus.values_mut() {
        for surface in gpu.surfaces.values_mut() {
            flush_gamma(surface, gains, CommitMode::Flip);
        }
    }
}

impl Backend for DrmBackend {
    const HAS_RELATIVE_MOTION: bool = true;
    const FLIP_FLUTTER_TEXTURE: bool = true;
    const RUNS_PORTAL_BACKEND: bool = true;
    const RUNS_NOTIFICATION_SERVER: bool = true;
    const RUNS_SYSTEM_TRAY_WATCHER: bool = true;
    const CAN_BLANK: bool = true;
    const CONTROLS_BACKLIGHT: bool = true;
    const SUPPORTS_OUTPUT_TRANSFORM: bool = true;

    fn seat_name(&self) -> String {
        self.session.seat()
    }

    fn set_color_gains(&mut self, gains: [f64; 3]) {
        self.color_gains = gains;
        // Away from the VT the device is not ours: activation writes them.
        if !self.session.is_active() {
            return;
        }
        let shown = self.shown_color_gains();
        for gpu in self.gpus.values_mut() {
            for surface in gpu.surfaces.values_mut() {
                flush_gamma(surface, shown, CommitMode::Flip);
            }
        }
    }

    fn color_gains_supported(&self) -> bool {
        self.gpus
            .values()
            .flat_map(|gpu| gpu.surfaces.values())
            .any(|surface| surface.gamma.is_some())
    }

    fn get_session(&self) -> LibSeatSession {
        self.session.clone()
    }

    /// Writes neutral tables before asking for the switch: the seat hands the
    /// device over before the pause reaches the compositor, too late to write
    /// anything. A switch started elsewhere (`loginctl activate`) cannot be
    /// caught, and leaves the other VT tinted until it writes its own table.
    fn switch_vt(state: &mut State<Self>, vt: i32) {
        let backend = &mut state.backend_data;
        backend.gamma_handover = true;
        for gpu in backend.gpus.values_mut() {
            for surface in gpu.surfaces.values_mut() {
                // An output with a flip in flight takes it at that vblank.
                flush_gamma(surface, [1.0; 3], CommitMode::Blocking);
            }
        }
        if let Err(err) = backend.session.change_vt(vt) {
            error!(?err, "Failed switching virtual terminal.");
            end_gamma_handover(state);
            return;
        }
        let timer = Timer::from_duration(GAMMA_HANDOVER_TIMEOUT);
        if let Err(err) = state.loop_handle.insert_source(timer, |_, _, state| {
            if state.backend_data.session.is_active() {
                end_gamma_handover(state);
            }
            TimeoutAction::Drop
        }) {
            warn!(?err, "Failed to time the VT switch out");
        }
    }

    fn open_input_device(&mut self, path: &std::path::Path) -> std::io::Result<OwnedFd> {
        let fd = self
            .session
            .open(path, OFlags::RDONLY | OFlags::CLOEXEC | OFlags::NONBLOCK)
            .map_err(std::io::Error::other)?;
        // The seat daemon decides the flags of the fd it hands over; the
        // reader drains it until `EAGAIN`, so it must not block.
        let flags = smithay::reexports::rustix::fs::fcntl_getfl(&fd)?;
        smithay::reexports::rustix::fs::fcntl_setfl(&fd, flags | OFlags::NONBLOCK)?;
        Ok(fd)
    }

    fn close_input_device(&mut self, fd: OwnedFd) {
        if let Err(err) = self.session.close(fd) {
            debug!(?err, "Failed to close an input device through the session");
        }
    }

    fn input_session_active(&self) -> bool {
        self.session.is_active()
    }

    fn with_primary_renderer_mut<T>(
        &mut self,
        f: impl FnOnce(&mut GlesRenderer) -> T,
    ) -> Option<T> {
        let render_node = self.render_node()?;
        let mut renderer = self.gpu_manager.single_renderer(&render_node).ok()?;
        Some(f(renderer.as_mut()))
    }

    fn new_swapchain(&mut self, width: u32, height: u32) -> ViewSwapchain {
        let formats = self
            .with_primary_renderer_mut(|renderer| {
                renderer.egl_context().dmabuf_texture_formats().clone()
            })
            .unwrap_or_default();
        if formats.iter().next().is_none() {
            // Software EGL (kms_swrast/llvmpipe) may expose no dmabuf
            // formats. Flutter can still render into plain GL textures; the
            // DRM compositor samples those into its scanout buffers.
            warn!("EGL exposes no dmabuf formats; using texture-backed Flutter buffers");
            return ViewSwapchain::texture(width, height);
        }
        let modifiers = formats
            .iter()
            .map(|format| format.modifier)
            .collect::<Vec<_>>();
        let dmabuf_allocator: Box<dyn Allocator<Buffer = Dmabuf, Error = AnyError>> = {
            let gbm_allocator = GbmAllocator::new(
                self.get_primary_gpu_data_mut().gbm_device.clone(),
                GbmBufferFlags::RENDERING,
            );
            Box::new(DmabufAllocator(gbm_allocator))
        };

        ViewSwapchain::Dmabuf(Swapchain::new(
            dmabuf_allocator,
            width,
            height,
            Fourcc::Argb8888,
            modifiers,
        ))
    }

    fn new_texture(&mut self, width: u32, height: u32) -> Option<GlesTexture> {
        match self.with_primary_renderer_mut(|renderer| {
            renderer.create_buffer(Fourcc::Abgr8888, (width as i32, height as i32).into())
        })? {
            Ok(texture) => Some(texture),
            Err(err) => {
                warn!("Failed to allocate a Flutter backing texture: {err}");
                None
            }
        }
    }

    fn capture_dmabuf_setup(&mut self) -> Option<super::CaptureDmabufSetup> {
        // Only the RGBA byte order the capture readback already produces
        // (Abgr8888 maps back as R,G,B,A) is offered, so the dmabuf path
        // and the shared-memory path agree on channels.
        let formats = self.with_primary_renderer_mut(|renderer| {
            renderer
                .egl_context()
                .dmabuf_texture_formats()
                .iter()
                .filter(|format| format.code == Fourcc::Abgr8888)
                .map(|format| (format.code, format.modifier))
                .collect::<Vec<_>>()
        })?;
        if formats.is_empty() {
            return None;
        }
        Some(super::CaptureDmabufSetup {
            allocator: std::rc::Rc::new(self.get_primary_gpu_data_mut().gbm_device.clone()),
            formats,
        })
    }

    fn set_output_vrr(state: &mut State<DrmBackend>, output_name: &str, enabled: bool) {
        for gpu_data in state.backend_data.gpus.values_mut() {
            for surface in gpu_data.surfaces.values_mut() {
                if surface.name != output_name {
                    continue;
                }
                match surface.compositor.vrr_supported(surface.connector_handle) {
                    Ok(VrrSupport::Supported) => {
                        if let Err(err) = surface.compositor.use_vrr(enabled) {
                            warn!("Failed to toggle VRR on {output_name}: {err:?}");
                        } else {
                            info!(
                                "VRR {} for gaming mode on {output_name}",
                                if enabled { "enabled" } else { "disabled" }
                            );
                        }
                    }
                    // A modeset here would flicker the output while entering or
                    // leaving the game, so leave the mode alone.
                    Ok(support) => {
                        debug!("VRR not toggled on {output_name}: {support:?}");
                    }
                    Err(err) => {
                        warn!("Could not query VRR support on {output_name}: {err:?}");
                    }
                }
                return;
            }
        }
    }
}

impl DrmBackend {
    fn get_primary_gpu_data_mut(&mut self) -> &mut GpuData {
        self.gpus.get_mut(&self.primary_node).unwrap()
    }

    /// The render GPU's render node, its key in the [`GpuManager`]. `None`
    /// until the render GPU is added.
    fn render_node(&self) -> Option<DrmNode> {
        self.gpus.get(&self.primary_node).map(|gpu| gpu.render_node)
    }
}

#[derive(Debug, PartialEq)]
struct UdevOutputId {
    device_id: DrmNode,
    crtc: crtc::Handle,
}

// we cannot simply pick the first supported format of the intersection of *all* formats, because:
// - we do not want something like Abgr4444, which looses color information, if something better is available
// - some formats might perform terribly
// - we might need some work-arounds, if one supports modifiers, but the other does not
//
// So lets just pick `ABGR2101010` (10-bit) or `ARGB8888` (8-bit) for now, they are widely supported.
//
// The 10-bit format is only ever `ABGR2101010`: the composite of an output on
// another GPU is rendered in the output's format, and the NVIDIA proprietary
// driver renders 10-bit only as `XB30`/`AB30`, not `XR30`/`AR30`.
const SUPPORTED_FORMATS: &[Fourcc] = &[Fourcc::Abgr2101010, Fourcc::Abgr8888, Fourcc::Argb8888];
const SUPPORTED_FORMATS_8BIT_ONLY: &[Fourcc] = &[Fourcc::Abgr8888, Fourcc::Argb8888];

impl DmabufHandler for State<DrmBackend> {
    fn dmabuf_state(&mut self) -> &mut DmabufState {
        self.dmabuf_state.as_mut().unwrap()
    }

    fn dmabuf_imported(
        &mut self,
        _global: &DmabufGlobal,
        dmabuf: Dmabuf,
        notifier: ImportNotifier,
    ) {
        // Client buffers are composited on the render GPU, whatever output
        // shows them: that is where they must import.
        let imported = self
            .backend_data
            .with_primary_renderer_mut(|renderer| renderer.import_dmabuf(&dmabuf, None).is_ok())
            .unwrap_or(false);
        if imported {
            dmabuf.set_node(self.backend_data.primary_gpu);
            let _ = notifier.successful::<State<DrmBackend>>();
        } else {
            notifier.failed();
        }
    }
}

/// How many times to (re)try opening and activating the primary GPU, and how
/// long to wait between attempts.
///
/// A display manager starts the session compositor while the greeter's own
/// compositor may still be releasing DRM master; 25 attempts spaced 200 ms
/// apart wait up to five seconds for that handoff. When nothing else holds the
/// device the first attempt succeeds, so a normal start is not delayed.
const PRIMARY_DEVICE_ATTEMPTS: u32 = 25;
const PRIMARY_DEVICE_RETRY_DELAY: Duration = Duration::from_millis(200);

/// Opens and activates the primary GPU, retrying while another DRM master
/// (typically the display manager's greeter) is still releasing the device.
///
/// Retrying the whole `device_added` call is safe: the only fallible steps that
/// run before any state is registered are opening the device and acquiring
/// master, so a failed attempt leaves nothing behind. A non-transient error, or
/// the final attempt, aborts with a panic rather than leaving the user with a
/// half-initialized compositor.
fn acquire_primary_gpu(state: &mut State<DrmBackend>, node: DrmNode) {
    let path = node.dev_path().unwrap();
    for attempt in 1..=PRIMARY_DEVICE_ATTEMPTS {
        match state.device_added(node, &path) {
            Ok(()) => return,
            Err(err) if err.is_transient() && attempt < PRIMARY_DEVICE_ATTEMPTS => {
                warn!(
                    "Primary GPU not ready ({err}); retrying in {PRIMARY_DEVICE_RETRY_DELAY:?} (attempt {attempt}/{PRIMARY_DEVICE_ATTEMPTS})"
                );
                std::thread::sleep(PRIMARY_DEVICE_RETRY_DELAY);
            }
            Err(err) => panic!("Failed to initialize the primary GPU: {err}"),
        }
    }
}

/// Where the kernel lists DRM devices and their connectors.
const SYSFS_DRM: &str = "/sys/class/drm";

/// Whether `connector` (`eDP-1`) is a laptop's or tablet's own panel.
fn is_builtin_panel(connector: &str) -> bool {
    ["eDP-", "LVDS-", "DSI-"]
        .iter()
        .any(|panel| connector.starts_with(panel))
}

/// Whether the machine has a built-in panel, on or off. Read once: it cannot
/// be unplugged.
fn has_builtin_panel() -> bool {
    static HAS: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *HAS.get_or_init(|| {
        std::fs::read_dir(SYSFS_DRM)
            .into_iter()
            .flatten()
            .flatten()
            .any(|entry| {
                // `card<N>-<type>-<index>`.
                let name = entry.file_name();
                name.to_str()
                    .and_then(|name| name.split_once('-'))
                    .is_some_and(|(_, kind)| is_builtin_panel(kind))
                    && std::fs::read_to_string(entry.path().join("status"))
                        .is_ok_and(|status| status.trim() == "connected")
            })
    })
}

/// How far a touchscreen's size may be from its panel's, in millimetres: both
/// are reported by the hardware, and neither exactly.
const TOUCH_SIZE_TOLERANCE: f64 = 10.0;

/// The output a touchscreen covers, among `outputs` (each with its connector
/// name and physical size): the one it is configured for (udev's `WL_OUTPUT`),
/// and no other; else the one of its size; else the built-in panel, and no
/// other on a machine that has one (`builtin_panel`); else the first output.
fn touch_output_index(
    outputs: &[(String, (f64, f64))],
    builtin_panel: bool,
    configured: Option<&str>,
    size: Option<(f64, f64)>,
) -> Option<usize> {
    if let Some(configured) = configured {
        return outputs.iter().position(|(name, _)| name == configured);
    }
    let builtin = outputs.iter().position(|(name, _)| is_builtin_panel(name));
    let distance = |(width, height): (f64, f64)| {
        let (touch_width, touch_height) = size?;
        (width > 0.0 && height > 0.0)
            .then(|| {
                (width - touch_width)
                    .abs()
                    .max((height - touch_height).abs())
            })
            .filter(|distance| *distance <= TOUCH_SIZE_TOLERANCE)
    };
    // The built-in panel wins over a monitor of the same size.
    if let Some(builtin) = builtin.filter(|index| distance(outputs[*index].1).is_some()) {
        return Some(builtin);
    }
    outputs
        .iter()
        .enumerate()
        .filter_map(|(index, (_, size))| Some((index, distance(*size)?)))
        .min_by(|(_, a), (_, b)| a.total_cmp(b))
        .map(|(index, _)| index)
        .or(builtin)
        // The panel is off: its touches are not for another monitor.
        .or_else(|| (!builtin_panel && !outputs.is_empty()).then_some(0))
}

/// Where a touch is, in global compositor space: on the output its device
/// covers, which the touchscreen turns with.
fn touch_location<E>(data: &State<DrmBackend>, event: &E) -> Option<Point<f64, Logical>>
where
    E: AbsolutePositionEvent<LibinputInputBackend>,
{
    let device = event.device();
    let outputs: Vec<&Output> = data.space.outputs().collect();
    let candidates: Vec<(String, (f64, f64))> = outputs
        .iter()
        .map(|output| {
            let size = output.physical_properties().size;
            (output.name(), (f64::from(size.w), f64::from(size.h)))
        })
        .collect();
    let index = touch_output_index(
        &candidates,
        has_builtin_panel(),
        device.output_name().as_deref(),
        device.size(),
    )?;
    let output = outputs[index];
    let geometry = data.space.output_geometry(output)?;
    let transform = output.current_transform();
    let size = transform.invert().transform_size(geometry.size);
    Some(
        transform.transform_point_in(event.position_transformed(size), &size.to_f64())
            + geometry.loc.to_f64(),
    )
}

/// The connected connectors of `gpu` (a `/dev/dri/card*` path), by type and
/// index (`eDP-1`, `HDMI-A-2`), read from the connectors `sysfs_drm` lists as
/// `card<N>-<type>-<index>/status`.
fn connected_connectors(sysfs_drm: &Path, gpu: &Path) -> Vec<String> {
    let Some(card) = gpu.file_name().and_then(|name| name.to_str()) else {
        return Vec::new();
    };
    std::fs::read_dir(sysfs_drm)
        .into_iter()
        .flatten()
        .filter_map(|entry| entry.ok()?.file_name().into_string().ok())
        .filter_map(|connector| {
            let kind = connector.strip_prefix(card)?.strip_prefix('-')?.to_owned();
            std::fs::read_to_string(sysfs_drm.join(&connector).join("status"))
                .is_ok_and(|status| status.trim() == "connected")
                .then_some(kind)
        })
        .collect()
}

/// The GPU among `gpus` (`/dev/dri/card*` paths) that drives a connected
/// built-in panel (eDP, LVDS or DSI), read from `sysfs_drm` (see
/// [`connected_connectors`]).
fn gpu_with_builtin_panel(
    sysfs_drm: &Path,
    gpus: &[std::path::PathBuf],
) -> Option<std::path::PathBuf> {
    gpus.iter()
        .find(|gpu| {
            connected_connectors(sysfs_drm, gpu)
                .iter()
                .any(|kind| is_builtin_panel(kind))
        })
        .cloned()
}

/// Runs the compositor on the DRM backend.
///
/// `real_session` is the `--session` marker: only the user's login session
/// publishes its environment to the systemd user manager and the D-Bus
/// activation environment. Both are shared by every session of the user, and
/// a DRM run without the marker (a debug build started from a TTY) has no
/// session wrapper to undo the import when it ends, so importing would leave
/// the live session's services and xdg-autostart units pointed at a display
/// that dies with the debug run.
pub fn run_drm_backend(real_session: bool) {
    let mut event_loop = EventLoop::try_new().unwrap();
    let display: Display<State<DrmBackend>> = Display::new().unwrap();
    let mut display_handle = display.handle();

    let (session, notifier) = match LibSeatSession::new() {
        Ok(ret) => ret,
        Err(err) => {
            error!("Could not initialize a session: {}", err);
            return;
        }
    };

    let primary_gpu = if let Ok(var) = std::env::var("DRM_DEVICE") {
        DrmNode::from_path(var).expect("Invalid drm device path")
    } else {
        let gpus = all_gpus(session.seat()).unwrap_or_default();
        // The GPU driving the built-in panel renders: the panel is always
        // lit, and is then composited without a copy between GPUs. Firmware
        // can boot on a discrete GPU that only drives the external ports.
        let panel_gpu = gpu_with_builtin_panel(Path::new(SYSFS_DRM), &gpus)
            .and_then(|path| DrmNode::from_path(path).ok());
        let boot_gpu = || {
            primary_gpu(session.seat())
                .ok()
                .flatten()
                .and_then(|path| DrmNode::from_path(path).ok())
        };
        let gpu = panel_gpu
            .or_else(boot_gpu)
            .and_then(|node| node.node_with_type(NodeType::Render).and_then(Result::ok))
            .or_else(|| {
                gpus.into_iter()
                    .find_map(|path| DrmNode::from_path(path).ok())
            });
        let Some(gpu) = gpu else {
            error!("No DRM GPU is available; cannot start a session compositor");
            return;
        };
        gpu
    };
    let Some(primary_node) = primary_gpu
        .node_with_type(NodeType::Primary)
        .and_then(|x| x.ok())
    else {
        error!("The render GPU has no primary DRM node; cannot start a session compositor");
        return;
    };
    // Clients are told about the render GPU by its render node when it has
    // one, whichever node `DRM_DEVICE` or the seat named.
    let primary_gpu = primary_gpu
        .node_with_type(NodeType::Render)
        .and_then(Result::ok)
        .unwrap_or(primary_gpu);
    info!("Using {} as the render GPU.", primary_gpu);

    // The composite must not queue behind a GPU-bound client: a game that
    // saturates the GPU would otherwise hold back the compositor's frame
    // (and the flip waiting on its fence) by a whole refresh. Drivers that
    // do not support or grant high priority fall back to the default; Smithay
    // logs the level actually granted.
    let gpu_manager =
        match GpuManager::new(GbmGlesApi::with_context_priority(ContextPriority::High)) {
            Ok(gpu_manager) => gpu_manager,
            Err(err) => {
                error!("Failed to create the GPU manager: {err}");
                return;
            }
        };

    let udev_backend = match UdevBackend::new(session.seat()) {
        Ok(ret) => ret,
        Err(err) => {
            error!(error = ?err, "Failed to initialize udev backend");
            return;
        }
    };

    let mut libinput_context =
        Libinput::new_with_udev::<LibinputSessionInterface<LibSeatSession>>(session.clone().into());
    libinput_context.udev_assign_seat(&session.seat()).unwrap();
    let libinput_backend = LibinputInputBackend::new(libinput_context.clone());

    let settings_manager = settings::SettingsManager::new(
        event_loop.handle(),
        |data: &mut State<DrmBackend>| {
            let settings = data.settings_manager.get_settings();
            let environment_changed = data.apply_veshell_settings(&settings);
            for mut device in data.input_devices.clone() {
                State::<DrmBackend>::apply_libinput_settings(
                    &settings.mouse_and_touchpad,
                    &mut device,
                );
            }
            // User environment variables reach systemd services, D-Bus
            // activation and xdg-autostart only through an explicit import;
            // removed ones must also be unset there. The session variables are
            // re-imported just below, so they are left to the import. Only a
            // real session touches the user's shared managers (see
            // `run_drm_backend`).
            if let Some(removed) = environment_changed.filter(|_| data.backend_data.real_session) {
                let removed: Vec<String> = removed
                    .into_iter()
                    .filter(|name| !SESSION_IMPORTED_VARIABLES.contains(&name.as_str()))
                    .collect();
                spawn_environment_unset(&removed);
                spawn_environment_import(&imported_variable_names(&settings.environment), None);
            }
        },
        |data, monitor_name| {
            info!("Monitor settings updated of {}", monitor_name);
            let config: settings::MonitorConfiguration = data
                .settings_manager
                .get_monitor_configuration(monitor_name)
                .unwrap();

            data.apply_monitor_configuration_to_drm_surface(monitor_name, &config);

            if let Some(output) = data.get_output_by_name(monitor_name) {
                let any_changes =
                    data.apply_monitor_configuration_to_output(&output.clone(), config);

                if any_changes {
                    data.determine_highest_hz_crtc();
                    data.on_outputs_changed();
                }
            }
        },
    );
    let mut state = State::new(
        display,
        event_loop.handle(),
        DrmBackend {
            session,
            gpus: HashMap::new(),
            gpu_manager,
            primary_gpu,
            primary_node,
            highest_hz_crtc: HashMap::new(),
            pacing_crtc: None,
            vsync_clock: VsyncClock::new(Duration::from_millis(16)),
            vsync_timer: None,
            vsync_wanted: false,
            vsync_timer_firing: false,
            software_frame_interval: None,
            software_throttled_nodes: HashSet::new(),
            software_throttle_timer: None,
            render_scheduled: HashSet::new(),
            shell_paused_for_games: false,
            presentation: None,
            real_session,
            color_gains: [1.0; 3],
            gamma_handover: false,
        },
        None,
        settings_manager,
    );
    state.idle.set_request_render(idle_request_render);
    state.idle.set_apply_blank(idle_apply_blank);
    crate::gamepad::init(&mut state);

    event_loop
        .handle()
        .insert_source(notifier, move |event, &mut (), data| match event {
            SessionEvent::PauseSession => {
                libinput_context.suspend();
                info!("pausing session");
                // The session revokes the gamepads' fds too; they are
                // reopened on activation.
                crate::gamepad::suspend(data);
                // Input now goes to another VT we cannot observe, so freeze
                // the screensaver: no dim, blank or automatic power action.
                crate::idle::on_session_paused(data);

                for backend in data.backend_data.gpus.values_mut() {
                    // Park the KMS surfaces before dropping master. A page
                    // flip may still be in flight, and a flip left in
                    // Smithay's `pending_frame` past the pause makes
                    // `queue_frame` refuse to submit after the session is
                    // re-activated (it would wait for a vblank that never
                    // comes), wedging the output. `clear` drops the pending,
                    // queued and next frames and disables the planes; the
                    // first `queue_frame` after activation re-enables the
                    // surface.
                    for surface in backend.surfaces.values_mut() {
                        if let Err(err) = surface.compositor.clear() {
                            warn!("Failed to clear drm surface on session pause: {err:?}");
                        }
                        surface.frame_pending = false;
                        // The device is no longer ours here (the seat acked the
                        // pause first), so the neutral table went in before the
                        // switch was asked for (`switch_vt`). Activation writes
                        // Night Light's again.
                        if let Some(table) = surface.gamma.as_mut() {
                            table.invalidate();
                        }
                    }
                    backend.drm_device.pause();
                    backend.active_leases.clear();
                    /* if let Some(lease_global) = backend.leasing_global.as_mut() {
                        lease_global.suspend();
                    } */
                }
            }
            SessionEvent::ActivateSession => {
                info!("resuming session");
                data.backend_data.gamma_handover = false;
                let color_gains = data.backend_data.color_gains;
                // Switching back counts as activity; clear any dim/blank and
                // restart the idle countdown.
                crate::idle::on_session_activated(data);

                if let Err(err) = libinput_context.resume() {
                    error!("Failed to resume libinput context: {:?}", err);
                }
                crate::gamepad::resume(data);
                // Another session may have changed the keyboard LEDs.
                let led_state = data.keyboard.led_state();
                data.update_keyboard_leds(led_state);
                for (node, backend) in data
                    .backend_data
                    .gpus
                    .iter_mut()
                    .map(|(handle, backend)| (*handle, backend))
                {
                    // Switching away made the kernel take the CRTC and
                    // connectors over, so we must not assume our previous
                    // configuration survived. Put the device back into a known
                    // state: `activate(true)` disables every connector and
                    // plane and resets each surface, and the first full commit
                    // below re-enables them. This costs a modeset flicker on
                    // switch-back, which is preferable to a dead output.
                    //
                    // A failed master re-acquisition is transient (it can race
                    // the previous master's release), so log it and leave the
                    // surfaces alone instead of aborting the compositor; the
                    // next activation retries.
                    if let Err(err) = backend.drm_device.activate(true) {
                        error!("Failed to activate drm backend: {err:?}");
                        continue;
                    }
                    for surface in backend.surfaces.values_mut() {
                        if let Err(err) = surface.compositor.reset_state() {
                            warn!("Failed to reset drm surface state: {}", err);
                        }
                        // Any flip queued before the pause is gone; do not let
                        // it keep rendering blocked.
                        surface.frame_pending = false;
                        // Another session may have written its own table.
                        if let Some(table) = surface.gamma.as_mut() {
                            table.invalidate();
                        }
                        flush_gamma(surface, color_gains, CommitMode::Blocking);
                    }
                    if data.idle.is_blank() {
                        // Activation may restore connector power behind our
                        // back. Re-apply DPMS-off after Smithay refreshes its
                        // view of the resumed KMS state.
                        for surface in backend.surfaces.values_mut() {
                            if let Err(err) = surface.compositor.clear() {
                                warn!("Failed to restore DPMS-off after session activation: {err}");
                            }
                        }
                    } else {
                        data.loop_handle
                            .insert_idle(move |data| data.render(node, None));
                    }
                }
            }
        })
        .unwrap();

    // The render GPU first: the session cannot run without it. Then every
    // other GPU, whose outputs are composited on the render GPU and copied
    // over; one that fails to open only loses its outputs.
    acquire_primary_gpu(&mut state, primary_node);
    for (device_id, path) in udev_backend.device_list() {
        state.secondary_device_added(device_id, path);
    }

    info!(
        ?primary_gpu,
        "Trying to initialize EGL Hardware Acceleration",
    );
    let display_handle_for_egl = state.display_handle.clone();
    let dmabuf_formats = state
        .backend_data
        .with_primary_renderer_mut(|renderer| {
            match renderer.bind_wl_display(&display_handle_for_egl) {
                Ok(_) => info!("EGL hardware-acceleration enabled"),
                Err(err) => info!(?err, "Failed to initialize EGL hardware-acceleration"),
            }
            renderer.dmabuf_formats().clone()
        })
        .expect("the render GPU's renderer was created when it was added");

    state.gl = Some(Gles2::load_with(
        |s| unsafe { egl::get_proc_address(s) } as *const _
    ));

    // A software EGL context may expose no dmabuf formats at all. Do not
    // publish an empty dmabuf global: clients would bind it and be unable to
    // allocate a single buffer.
    state.dmabuf_state = if dmabuf_formats.iter().next().is_none() {
        warn!("EGL exposes no dmabuf formats; clients will use shared memory");
        None
    } else {
        let dmabuf_default_feedback =
            DmabufFeedbackBuilder::new(state.backend_data.primary_gpu.dev_id(), dmabuf_formats)
                .build()
                .unwrap();
        let mut dmabuf_state = DmabufState::new();
        let _dmabuf_global = dmabuf_state.create_global_with_default_feedback::<State<DrmBackend>>(
            &state.display_handle,
            &dmabuf_default_feedback,
        );
        Some(dmabuf_state)
    };
    // Presentation-time: clients (Xwayland's Present, Mesa's Vulkan WSI,
    // DXVK) pace vsync'd frames on the presented timestamps instead of
    // guessing. Every feedback is answered (see `present_callbacks`), so a
    // client waiting on one never stalls.
    state.backend_data.presentation = Some(PresentationState::new::<State<DrmBackend>>(
        &state.display_handle,
        Monotonic::ID as u32,
    ));

    // Start the Flutter engine.
    let (flutter_engine, EmbedderChannels { rx_baton }) = match FlutterEngine::new(&mut state) {
        Ok(engine) => engine,
        Err(err) => {
            error!("Failed to initialize the Flutter engine: {err}");
            return;
        }
    };
    state.flutter_engine = Some(flutter_engine);

    let nodes_available: Vec<DrmNode> = state.backend_data.gpus.keys().copied().collect();

    // Initialize already present connectors.
    for node in nodes_available {
        state.device_changed(node, OutputUpdates::Deferred);
    }
    // Publish the complete initial layout once, rather than every partial
    // layout. Outputs are still mapped individually for default placement.
    state.determine_highest_hz_crtc();
    state.on_outputs_changed();

    // Delivers the vblanks no flip reports (see `State::on_vsync_timer`); it
    // runs while something waits for a frame that no flip will answer.
    state.request_vsync();

    // Mandatory formats by the Wayland spec.
    // TODO: Add more formats based on the GLES version.
    state
        .shm_state
        .update_formats([wl_shm::Format::Argb8888, wl_shm::Format::Xrgb8888]);

    event_loop
        .handle()
        .insert_source(libinput_backend, move |event, _, data| {
            let _dh = data.display_handle.clone();
            if !matches!(
                event,
                InputEvent::DeviceAdded { .. } | InputEvent::DeviceRemoved { .. }
            ) {
                crate::idle::on_activity(data);
            }
            match event {
                InputEvent::DeviceAdded { mut device } => {
                    data.input_devices.insert(device.clone());
                    if device.has_capability(input::DeviceCapability::Touch) {
                        data.add_touch();
                    }
                    let settings = data.settings_manager.get_settings();
                    State::<DrmBackend>::apply_libinput_settings(
                        &settings.mouse_and_touchpad,
                        &mut device,
                    );
                    // A new keyboard starts with its LEDs off; hand it the
                    // current lock state (Num Lock may already be on).
                    let led_state = data.keyboard.led_state();
                    data.update_keyboard_leds(led_state);
                }
                InputEvent::DeviceRemoved { device } => {
                    data.input_devices.remove(&device);
                    if !data
                        .input_devices
                        .iter()
                        .any(|device| device.has_capability(input::DeviceCapability::Touch))
                    {
                        data.remove_touch();
                    }
                }
                InputEvent::Keyboard { event } => {
                    handle_keyboard_event(
                        data,
                        event.key_code(),
                        event.state(),
                        event.time(),
                        false,
                    );
                }
                InputEvent::PointerMotion { event } => {
                    let device_id = event.device().id_product() as i32;
                    data.on_pointer_motion::<LibinputInputBackend>(event, device_id, 0)
                }
                InputEvent::PointerMotionAbsolute { event } => {
                    let device_id = event.device().id_product() as i32;
                    data.on_pointer_motion_absolute::<LibinputInputBackend>(event, device_id, 0)
                }
                InputEvent::PointerButton { event } => {
                    let device_id = event.device().id_product() as i32;
                    let view_id = data.view_id_under_pointer();
                    data.on_pointer_button::<LibinputInputBackend>(event, device_id, view_id);
                }
                InputEvent::PointerAxis { event } => {
                    let device_id = event.device().id_product() as i32;
                    let view_id = data.view_id_under_pointer();
                    data.on_pointer_axis::<LibinputInputBackend>(event, device_id, view_id);
                }
                InputEvent::GestureSwipeBegin { event } => {
                    // Whether the swipe goes to the shell is decided here, once,
                    // so the shell sees a complete begin/update/end sequence.
                    data.shell_swipe_fingers = None;
                    if !data.shell_gestures_allowed() {
                        return;
                    }
                    let fingers = event.fingers();
                    data.shell_swipe_fingers = Some(fingers);
                    data.flutter_engine_mut()
                        .platform_method_channel
                        .invoke_method(
                            "gesture_swipe_begin",
                            Some(Box::new(json!(GestureSwipeBeginEventMessage {
                                time: event.time().millis(),
                                fingers,
                                natural_scroll: event
                                    .device()
                                    .config_scroll_natural_scroll_enabled(),
                                direct: false,
                            }))),
                            None,
                        );
                }
                InputEvent::GestureSwipeUpdate { event } => {
                    if data.shell_swipe_fingers.is_none() {
                        return;
                    }
                    if !data.shell_gestures_allowed() {
                        // The session locked, a game took the input or a
                        // screenshot selection started mid-swipe: close the
                        // shell's gesture without committing it.
                        data.cancel_shell_swipe(event.time().millis());
                        return;
                    }
                    let fingers = event.fingers();
                    let mut delta_x = event.dx_unaccelerated();
                    let mut delta_y = event.dy_unaccelerated();

                    let device = event.device();
                    if device.config_scroll_natural_scroll_enabled() {
                        delta_x = -delta_x;
                        delta_y = -delta_y;
                    }

                    data.flutter_engine_mut()
                        .platform_method_channel
                        .invoke_method(
                            "gesture_swipe_update",
                            Some(Box::new(json!(GestureSwipeUpdateEventMessage {
                                time: event.time().millis(),
                                fingers,
                                delta_x,
                                delta_y
                            }))),
                            None,
                        );
                }
                InputEvent::GestureSwipeEnd { event } => {
                    let Some(fingers) = data.shell_swipe_fingers.take() else {
                        return;
                    };
                    let cancelled = event.cancelled() || !data.shell_gestures_allowed();
                    data.flutter_engine_mut()
                        .platform_method_channel
                        .invoke_method(
                            "gesture_swipe_end",
                            Some(Box::new(json!(GestureSwipeEndEventMessage {
                                time: event.time().millis(),
                                fingers,
                                cancelled,
                            }))),
                            None,
                        );
                }
                InputEvent::GesturePinchBegin { event } => {
                    let device_id = event.device().id_product() as i32;
                    let view_id = data.view_id_under_pointer();
                    data.on_gesture_pinch_begin::<LibinputInputBackend>(event, device_id, view_id);
                }
                InputEvent::GesturePinchUpdate { event } => {
                    data.on_gesture_pinch_update::<LibinputInputBackend>(event);
                }
                InputEvent::GesturePinchEnd { event } => {
                    data.on_gesture_pinch_end::<LibinputInputBackend>(event);
                }
                InputEvent::GestureHoldBegin { event: _ } => {}
                InputEvent::GestureHoldEnd { event: _ } => {}
                InputEvent::TouchDown { event } => {
                    if let Some(location) = touch_location(data, &event) {
                        let device = event.device().sysname().to_owned();
                        data.on_touch_down(&device, event.slot(), location, event.time());
                    }
                }
                InputEvent::TouchMotion { event } => {
                    if let Some(location) = touch_location(data, &event) {
                        let device = event.device().sysname().to_owned();
                        data.on_touch_motion(&device, event.slot(), location, event.time());
                    }
                }
                InputEvent::TouchUp { event } => {
                    let device = event.device().sysname().to_owned();
                    data.on_touch_up(&device, event.slot(), event.time());
                }
                InputEvent::TouchCancel { event } => {
                    let device = event.device().sysname().to_owned();
                    data.on_touch_cancel(&device, event.slot());
                }
                InputEvent::TouchFrame { event: _ } => data.on_touch_frame(),
                InputEvent::TabletToolAxis { event: _ } => {}
                InputEvent::TabletToolProximity { event: _ } => {}
                InputEvent::TabletToolTip { event: _ } => {}
                InputEvent::TabletToolButton { event: _ } => {}
                InputEvent::SwitchToggle { event: _ } => {}
                InputEvent::Special(_) => {}
            }
            //data.handle_input(&event);
        })
        .unwrap();

    event_loop
        .handle()
        .insert_source(udev_backend, move |event, _, data| match event {
            UdevEvent::Added { device_id, path } => {
                if let Some(node) = data.secondary_device_added(device_id, &path) {
                    data.device_changed(node, OutputUpdates::Immediate);
                }
            }
            UdevEvent::Changed { device_id } => {
                if let Ok(node) = DrmNode::from_dev_id(device_id) {
                    // A GPU left closed for want of a display opens with its
                    // first one.
                    if !data.backend_data.gpus.contains_key(&node) {
                        if let Some(path) = node.dev_path() {
                            data.secondary_device_added(device_id, &path);
                        }
                    }
                    data.device_changed(node, OutputUpdates::Immediate)
                }
            }
            UdevEvent::Removed { device_id } => {
                if let Ok(node) = DrmNode::from_dev_id(device_id) {
                    data.device_removed(node)
                }
            }
        })
        .unwrap();

    // Mandatory formats by the Wayland spec.
    // TODO: Add more formats based on the GLES version.
    state
        .shm_state
        .update_formats([wl_shm::Format::Argb8888, wl_shm::Format::Xrgb8888]);

    event_loop
        .handle()
        .insert_source(rx_baton, move |baton, _, data| {
            if let CalloopEvent::Msg(baton) = baton {
                data.batons.push(baton);
                // Flutter waits for its next vsync.
                data.sync_vsync_timer();
            }
        })
        .unwrap();

    // Sets `DISPLAY`, so it must come before the environment import below.
    state::State::<DrmBackend>::start_xwayland(&mut state);

    // Let Flutter tasks and page flips run while the activation environment is
    // imported. Services must still wait for the import before being notified.
    let (environment_imported, rx_environment_imported) = channel::channel();
    event_loop
        .handle()
        .insert_source(rx_environment_imported, |event, _, _| {
            if let CalloopEvent::Msg(()) = event {
                if let Err(err) = sd_notify::notify(true, &[NotifyState::Ready]) {
                    warn!("error notifying systemd: {err:?}");
                }
                if let Err(err) = notify_fd() {
                    warn!("error notifying fd: {err:?}");
                }
            }
        })
        .unwrap();
    // Import the compositor's environment (including the user's variables,
    // already applied in `State::new`) plus their names, so the session's
    // systemd user manager and D-Bus activation environment share it. A run
    // without `--session` leaves both to the user's real session and is ready
    // at once.
    if real_session {
        let imported_names =
            imported_variable_names(&state.settings_manager.get_settings().environment);
        spawn_environment_import(&imported_names, Some(environment_imported));
    } else {
        info!("Not a --session run: leaving the user manager environment untouched");
        let _ = environment_imported.send(());
    }

    // Logging out sends SIGTERM: leave through the exit below, which hands
    // the outputs over neutral, instead of dying on the spot.
    crate::termination::install(&event_loop.handle());

    while state.running.load(Ordering::SeqCst) {
        let result = event_loop.dispatch(None, &mut state);
        if result.is_err() {
            state.running.store(false, Ordering::SeqCst);
        } else {
            display_handle.flush_clients().unwrap();
        }
    }

    state.before_shutdown();

    // Teardown, from here, can block (the neutral tables below wait for any
    // flip, `Drop`s join threads); bound it so it cannot leave the process
    // holding DRM master and the seat.
    crate::arm_shutdown_watchdog();

    // Whatever takes the outputs over next (a greeter, the console) must not
    // inherit Night Light's tint.
    if state.backend_data.session.is_active() {
        for gpu in state.backend_data.gpus.values_mut() {
            for surface in gpu.surfaces.values_mut() {
                restore_gamma(surface);
            }
        }
    }
}

impl State<DrmBackend> {
    /// Default placement for a newly connected output: to the right of the
    /// current layout's rightmost edge, or the origin when no output is
    /// mapped yet.
    fn default_output_position(&self) -> Point<i32, Logical> {
        place_new_output(
            self.space
                .outputs()
                .filter_map(|output| self.space.output_geometry(output)),
        )
    }

    fn determine_highest_hz_crtc(&mut self) {
        let outputs: Vec<(DrmNode, crtc::Handle, i32)> = self
            .space
            .outputs()
            .filter_map(|output| {
                // Ignore outputs that don't have a mode or an id (e.g. leased
                // or non-desktop outputs).
                let refresh = output.current_mode()?.refresh;
                let id = output.user_data().get::<UdevOutputId>()?;
                Some((id.device_id, id.crtc, refresh))
            })
            .collect();

        let (per_node, pacing) = select_pacing_crtcs(&outputs);
        self.backend_data.highest_hz_crtc = per_node;
        let changed = self
            .backend_data
            .pacing_crtc
            .map(|(_, node, crtc)| (node, crtc))
            != pacing.map(|(_, node, crtc)| (node, crtc));
        self.backend_data.pacing_crtc = pacing;

        // The pacing output's exact period, from its mode's timings; its
        // advertised refresh is rounded.
        let interval = pacing.and_then(|(mhz, node, crtc)| {
            let mode_interval = self
                .backend_data
                .gpus
                .get(&node)
                .and_then(|gpu| gpu.surfaces.get(&crtc))
                .and_then(|surface| vsync_clock::mode_interval(&surface.compositor.current_mode()));
            mode_interval.or_else(|| {
                Some(Duration::from_nanos(
                    (1_000_000_000_000u64 / (mhz.max(1) as u64)).max(1),
                ))
            })
        });
        if let Some(interval) = interval {
            if changed || interval != self.backend_data.vsync_clock.interval() {
                self.backend_data.vsync_clock = VsyncClock::new(interval);
            }
        }
    }
}

/// Placement for a newly connected output: to the right of the current
/// layout's rightmost edge, or the origin when nothing is mapped.
///
/// Kept free of `self` so the placement rule can be unit tested independently
/// of a live compositor.
fn place_new_output(
    existing: impl Iterator<Item = Rectangle<i32, Logical>>,
) -> Point<i32, Logical> {
    let rightmost = existing
        .map(|geometry| geometry.loc.x + geometry.size.w)
        .max()
        .unwrap_or(0);
    (rightmost, 0).into()
}

/// Pick the fastest-refresh CRTC for every node, plus the single
/// globally-fastest `(refresh, node, crtc)`.
///
/// The per-node maxima drive each node's own rendering, while the global
/// maximum paces the shared Flutter context. Kept free of `self` (and generic
/// over the node key) so the selection can be unit tested.
fn select_pacing_crtcs<K>(
    outputs: &[(K, crtc::Handle, i32)],
) -> (
    HashMap<K, (i32, crtc::Handle)>,
    Option<(i32, K, crtc::Handle)>,
)
where
    K: Copy + Eq + std::hash::Hash,
{
    let mut per_node: HashMap<K, (i32, crtc::Handle)> = HashMap::new();
    let mut pacing: Option<(i32, K, crtc::Handle)> = None;

    for &(node, crtc, refresh) in outputs {
        per_node
            .entry(node)
            .and_modify(|current| {
                if refresh > current.0 {
                    *current = (refresh, crtc);
                }
            })
            .or_insert((refresh, crtc));

        if pacing.map(|(best, _, _)| refresh > best).unwrap_or(true) {
            pacing = Some((refresh, node, crtc));
        }
    }

    (per_node, pacing)
}

#[allow(dead_code)]
struct GpuData {
    surfaces: HashMap<crtc::Handle, SurfaceData>,
    non_desktop_connectors: Vec<(connector::Handle, crtc::Handle)>,
    active_leases: Vec<DrmLease>,
    gbm_device: GbmDevice<DrmDeviceFd>,
    gbm_allocator: GbmAllocator<DrmDeviceFd>,
    drm_device: DrmDevice,
    drm_scanner: DrmScanner,
    render_node: DrmNode,
    registration_token: RegistrationToken,
    /// EGL has no DRM render node (llvmpipe/swrast, e.g. a VM without 3D
    /// acceleration). Composites are capped to keep the software rasterizer
    /// from free-running on virtual page flips.
    software_rendering: bool,
}

#[derive(Debug, thiserror::Error)]
#[allow(dead_code)]
enum DeviceAddError {
    #[error("Failed to open device using libseat: {0}")]
    DeviceOpen(libseat::Error),
    #[error("Failed to initialize drm device: {0}")]
    DrmDevice(DrmError),
    #[error("Failed to initialize gbm device: {0}")]
    GbmDevice(std::io::Error),
    #[error("Failed to access drm node: {0}")]
    DrmNode(CreateDrmNodeError),
    #[error("Failed to add device to GpuManager: {0}")]
    AddNode(egl::Error),
    #[error("Failed to create an EGL display: {0}")]
    EglDisplay(egl::Error),
    #[error("Failed to create the renderer: {0}")]
    Renderer(String),
}

impl DeviceAddError {
    /// Whether reopening and reactivating the device may succeed shortly.
    ///
    /// When a display manager hands the seat to this compositor, the greeter's
    /// own compositor may still hold DRM master for a moment; opening the node
    /// or activating it then fails with a permission/busy error that clears once
    /// the greeter releases the device. The remaining variants are
    /// configuration or hardware errors that a retry cannot fix.
    fn is_transient(&self) -> bool {
        match self {
            DeviceAddError::DeviceOpen(_) => true,
            DeviceAddError::DrmDevice(error) => is_transient_drm_error(error),
            _ => false,
        }
    }
}

/// Whether a DRM error can clear on its own once the previous master releases
/// the device. Mirrors the classification smithay uses to mark a
/// [`SwapBuffersError::TemporaryFailure`].
fn is_transient_drm_error(error: &DrmError) -> bool {
    match error {
        DrmError::DrmMasterFailed | DrmError::DeviceInactive => true,
        DrmError::Access(access) => matches!(
            access.source.kind(),
            ErrorKind::PermissionDenied | ErrorKind::WouldBlock | ErrorKind::Interrupted
        ),
        _ => false,
    }
}

/// Whether a connector change should publish its geometry immediately, or be
/// deferred so the initial connector scan can publish one complete layout.
#[derive(Clone, Copy)]
enum OutputUpdates {
    Immediate,
    Deferred,
}

/// Whether a libinput device is a touchpad.
///
/// libinput has no direct "is a touchpad" query, and the tap-to-click finger
/// count is a poor proxy — a touchpad whose hardware does not support tap
/// reports zero and would be mistaken for a mouse. The supported scroll methods
/// are reliable instead: touchpads always offer edge scrolling (and usually
/// two-finger), while mice and trackpoints only ever offer on-button scrolling
/// (`tp_scroll_get_methods` vs `evdev_scroll_get_methods` in libinput).
fn is_touchpad(device: &input::Device) -> bool {
    device.config_scroll_methods().iter().any(|method| {
        matches!(
            method,
            input::ScrollMethod::TwoFinger | input::ScrollMethod::Edge
        )
    })
}

/// Sets what makes a press of a touchpad a right or middle click.
///
/// Touchpads with separate buttons offer no click method and are left alone.
/// The default is written too, so that leaving another choice restores it.
fn apply_click_method(device: &mut input::Device, click_method: ClickMethod) {
    let available = device.config_click_methods();
    let method = match click_method {
        ClickMethod::Default => device.config_click_default_method(),
        ClickMethod::Areas => Some(input::ClickMethod::ButtonAreas),
        ClickMethod::Fingers => Some(input::ClickMethod::Clickfinger),
    };
    let Some(method) = method.filter(|method| available.contains(method)) else {
        return;
    };
    if let Err(err) = device.config_click_set_method(method) {
        warn!(?err, ?method, device = %device.name(), "Failed to set the click method");
    }
}

/// Sets whether a touchpad is used.
///
/// A mode the device does not offer (following the mice connected, for an
/// external touchpad) leaves it enabled.
fn apply_touchpad_enabled(device: &mut input::Device, enabled: TouchpadEnabled) {
    let mode = match enabled {
        TouchpadEnabled::Always => input::SendEventsMode::ENABLED,
        TouchpadEnabled::WithoutMouse => input::SendEventsMode::DISABLED_ON_EXTERNAL_MOUSE,
        TouchpadEnabled::Never => input::SendEventsMode::DISABLED,
    };
    let mode = if device.config_send_events_modes().contains(mode) {
        mode
    } else {
        input::SendEventsMode::ENABLED
    };
    if let Err(err) = device.config_send_events_set_mode(mode) {
        warn!(?err, ?mode, device = %device.name(), "Failed to enable or disable the touchpad");
    }
}

/// Sets a libinput device's pointer acceleration profile.
///
/// `Default` restores the device's own default profile rather than leaving
/// the current one, so switching back from `flat` or `adaptive` takes effect
/// without a replug. Devices without acceleration (keyboards, tablets in
/// absolute mode) and profiles a device does not offer are left alone.
fn apply_acceleration_profile(device: &mut input::Device, profile: AccelerationProfile) {
    if !device.config_accel_is_available() {
        return;
    }
    let profile = match profile {
        AccelerationProfile::Default => device.config_accel_default_profile(),
        AccelerationProfile::Adaptive => Some(input::AccelProfile::Adaptive),
        AccelerationProfile::Flat => Some(input::AccelProfile::Flat),
    };
    let Some(profile) = profile else {
        return;
    };
    if !device.config_accel_profiles().contains(&profile) {
        return;
    }
    if let Err(err) = device.config_accel_set_profile(profile) {
        warn!(?err, ?profile, device = %device.name(), "Failed to set acceleration profile");
    }
}

impl State<DrmBackend> {
    fn connector_connected(
        &mut self,
        node: DrmNode,
        connector: connector::Info,
        crtc: crtc::Handle,
        updates: OutputUpdates,
    ) {
        let interface_id = connector.interface_id() as u64;
        let (phys_w, phys_h) = connector.size().unwrap_or((0, 0));
        // Computed before borrowing the GPU state so it can read the space.
        let default_position = self.default_output_position();
        let layout_origin = self.output_layout_origin;
        let color_gains = self.backend_data.shown_color_gains();

        // The swapchain is allocated and scanned out on this GPU, so it takes
        // the formats this GPU renders to, as in a single-GPU setup: the
        // multi-GPU renderer copies the composite into it.
        let Some(device_render_node) = self.backend_data.gpus.get(&node).map(|gpu| gpu.render_node)
        else {
            return;
        };
        let (render_formats, texture_formats) = match self
            .backend_data
            .gpu_manager
            .single_renderer(&device_render_node)
        {
            Ok(mut renderer) => {
                let renderer: &mut GlesRenderer = renderer.as_mut();
                (
                    renderer.egl_context().dmabuf_render_formats().clone(),
                    renderer.dmabuf_formats(),
                )
            }
            Err(err) => {
                warn!(%node, "No renderer for the GPU of a new connector: {err}");
                return;
            }
        };

        let device = if let Some(device) = self.backend_data.gpus.get_mut(&node) {
            device
        } else {
            return;
        };

        let output_name = format!(
            "{}-{}",
            connector.interface().as_str(),
            connector.interface_id()
        );
        info!(?crtc, "Trying to setup connector {}", output_name,);

        let non_desktop = device
            .drm_device
            .get_properties(connector.handle())
            .ok()
            .and_then(|props| {
                let (info, value) = props
                    .into_iter()
                    .filter_map(|(handle, value)| {
                        let info = device.drm_device.get_property(handle).ok()?;
                        Some((info, value))
                    })
                    .find(|(info, _)| info.name().to_str() == Ok("non-desktop"))?;

                info.value_type().convert_value(value).as_boolean()
            })
            .unwrap_or(false);

        let display_info = display_info::for_connector(&device.drm_device, connector.handle());
        let make = display_info
            .as_ref()
            .and_then(|info| info.make())
            .unwrap_or_else(|| "Unknown".into());
        let model = display_info
            .as_ref()
            .and_then(|info| info.model())
            .unwrap_or_else(|| "Unknown".into());

        if non_desktop {
            info!(
                "Connector {} is non-desktop, setting up for leasing",
                output_name
            );
            device
                .non_desktop_connectors
                .push((connector.handle(), crtc));
            return;
        }

        info!("output_name: {}", output_name);

        // Desired geometry persisted under the connector name; absent means
        // "use the detected defaults". See `docs/specifications/monitor.md`
        // (section "State ownership").
        let monitor_configuration = self
            .settings_manager
            .get_monitor_configuration(&output_name);

        // Remember the desired mirror target so it can be resolved against the
        // live outputs (the target may connect or disconnect later). Direct
        // field access because `device` holds a mutable borrow of
        // `self.backend_data`.
        match monitor_configuration
            .as_ref()
            .and_then(|c| c.mirror_of.clone())
        {
            Some(target) => {
                self.mirror_of.insert(output_name.clone(), target);
            }
            None => {
                self.mirror_of.remove(&output_name);
            }
        }

        info!(
            "monitor_configuration: {:?}",
            monitor_configuration.is_some()
        );

        // Determine DRM mode from the monitor configuration or fallback to the preferred mode
        let (mode_to_use, preferred_mode) = pick_mode(&connector, monitor_configuration.as_ref());

        // Create the DrmSurface
        let surface =
            match device
                .drm_device
                .create_surface(crtc, mode_to_use, &[connector.handle()])
            {
                Ok(surface) => surface,
                Err(err) => {
                    warn!("Failed to create drm surface: {}", err);
                    return;
                }
            };

        let output = Output::new(
            output_name.clone(),
            PhysicalProperties {
                size: (phys_w as i32, phys_h as i32).into(),
                subpixel: connector.subpixel().into(),
                make,
                model,
                serial_number: String::new(),
            },
        );

        let global = output.create_global::<State<DrmBackend>>(&self.display_handle);
        for iterated_mode in connector.modes() {
            output.add_mode(Mode::from(*iterated_mode));
        }
        if let Some(preferred_mode) = preferred_mode {
            let wl_mode = Mode::from(preferred_mode);
            output.set_preferred(wl_mode);
        }

        let position = monitor_configuration
            .as_ref()
            // The stored location is absolute; the live layout is anchored
            // at the origin (see `output_layout`).
            .map(|monitor_configuration| {
                Point::from(monitor_configuration.location) - layout_origin
            })
            .unwrap_or(default_position);
        let scale = monitor_configuration
            .as_ref()
            .map(|m| m.fractionnal_scale)
            .unwrap_or(1.0);
        let transform = monitor_configuration
            .as_ref()
            .map(|m| Transform::from(m.transform))
            .unwrap_or(Transform::Normal);
        output.change_current_state(
            Some(Mode::from(mode_to_use)),
            Some(transform),
            Some(Scale::Fractional(scale)),
            Some(position),
        );

        let view_id = {
            let flutter_engine = self.flutter_engine.as_mut().unwrap();
            flutter_engine.add_view(interface_id, &output)
        };

        output
            .user_data()
            .insert_if_missing(|| OutputViewIdWrapper { view_id });

        output.user_data().insert_if_missing(|| UdevOutputId {
            crtc,
            device_id: node,
        });

        // The wrapper must exist before the output is mapped, otherwise input
        // routing can observe a mapped output without a view id.
        debug_assert_eq!(
            view_id_for_output(&output),
            Some(view_id),
            "output view id must be assigned before the output is mapped"
        );

        let color_formats = if std::env::var("ANVIL_DISABLE_10BIT").is_ok() {
            SUPPORTED_FORMATS_8BIT_ONLY
        } else {
            SUPPORTED_FORMATS
        };

        let driver = match device.drm_device.get_driver() {
            Ok(driver) => driver,
            Err(err) => {
                warn!("Failed to query drm driver: {}", err);
                return;
            }
        };

        let mut planes = surface.planes().clone();

        let game_feedback = game_dmabuf_feedback(
            self.backend_data.primary_gpu,
            device.render_node,
            node,
            &texture_formats,
            &surface,
        );

        // Using an overlay plane on a nvidia card breaks
        if driver
            .name()
            .to_string_lossy()
            .to_lowercase()
            .contains("nvidia")
            || driver
                .description()
                .to_string_lossy()
                .to_lowercase()
                .contains("nvidia")
        {
            planes.overlay = vec![];
        }

        let mut compositor = match DrmCompositor::new(
            &output,
            surface,
            Some(planes),
            device.gbm_allocator.clone(),
            GbmFramebufferExporter::new(device.gbm_device.clone(), device.render_node.into()),
            color_formats.iter().copied(),
            render_formats,
            device.drm_device.cursor_size(),
            Some(device.gbm_device.clone()),
        ) {
            Ok(compositor) => compositor,
            Err(err) => {
                warn!("Failed to create drm compositor: {}", err);
                return;
            }
        };

        let gamma =
            super::gamma::GammaTable::probe(compositor.surface(), device.drm_device.is_atomic());
        if gamma.is_none() {
            info!(output = %output_name, "No colour lookup table: Night Light cannot show here");
        }

        // A display connected while the screensaver is already blank must
        // not remain powered until the next user activity.
        if self.idle.is_blank() {
            if let Err(err) = compositor.clear() {
                warn!(output = %output_name, "Failed to DPMS-off newly connected output: {err}");
            }
        }

        let surface = SurfaceData {
            name: output_name.clone(),
            connector_handle: connector.handle(),
            dh: self.display_handle.clone(),
            device_id: node,
            crtc,
            render_node: device.render_node,
            global: Some(global),
            compositor,
            view_id,
            last_queue: None,
            last_gaming_present: None,
            frame_pending: false,
            redraw_requested: false,
            last_vblank: None,
            last_composite: None,
            game_feedback,
            scanout_feedback_surfaces: Vec::new(),
            queued_presentation: Vec::new(),
            gamma,
        };

        device.surfaces.insert(crtc, surface);
        // A new output starts with Night Light's table, which also clears one
        // left behind by an earlier DRM master.
        if let Some(surface) = device.surfaces.get_mut(&crtc) {
            flush_gamma(surface, color_gains, CommitMode::Blocking);
        }

        self.map_output(&output, position);
        if matches!(updates, OutputUpdates::Immediate) {
            self.determine_highest_hz_crtc();
            self.on_outputs_changed();
        }
        self.schedule_initial_render(node, crtc, self.loop_handle.clone());
    }

    fn connector_disconnected(
        &mut self,
        node: DrmNode,
        connector: connector::Info,
        crtc: crtc::Handle,
        updates: OutputUpdates,
    ) {
        let device = if let Some(device) = self.backend_data.gpus.get_mut(&node) {
            device
        } else {
            return;
        };

        let view_id = if let Some(pos) = device
            .non_desktop_connectors
            .iter()
            .position(|(handle, _)| *handle == connector.handle())
        {
            // Leased connectors never had a Flutter view created for them.
            let _ = device.non_desktop_connectors.remove(pos);
            None
        } else {
            device.surfaces.remove(&crtc).map(|surface| surface.view_id)
        };

        let output = self
            .space
            .outputs()
            .find(|o| {
                o.user_data()
                    .get::<UdevOutputId>()
                    .map(|id| id.device_id == node && id.crtc == crtc)
                    .unwrap_or(false)
            })
            .cloned();

        if let Some(view_id) = view_id {
            self.cancel_touches_in_view(view_id);
            self.flutter_engine.as_mut().unwrap().remove_view(view_id);
        }

        if let Some(output) = output {
            self.unmap_output(&output);
        }

        if matches!(updates, OutputUpdates::Immediate) {
            self.determine_highest_hz_crtc();
            self.on_outputs_changed();
        }
    }

    /// Opens a GPU and adds it to the [`GpuManager`]; its outputs are scanned
    /// by [`Self::device_changed`].
    ///
    /// Opening the device and acquiring master are the only steps that can
    /// fail transiently, and nothing is registered before them, so the render
    /// GPU's acquisition can retry the whole call (see
    /// [`acquire_primary_gpu`]). A later failure undoes what this call added.
    fn device_added(&mut self, node: DrmNode, path: &Path) -> Result<(), DeviceAddError> {
        info!(%node, ?path, "device_added");
        // Try to open the device
        let fd = self
            .backend_data
            .session
            .open(
                path,
                OFlags::RDWR | OFlags::CLOEXEC | OFlags::NOCTTY | OFlags::NONBLOCK,
            )
            .map_err(DeviceAddError::DeviceOpen)?;

        let fd = DrmDeviceFd::new(DeviceFd::from(fd));

        let (drm, notifier) =
            DrmDevice::new(fd.clone(), true).map_err(DeviceAddError::DrmDevice)?;

        let gbm_device = GbmDevice::new(fd.clone()).map_err(DeviceAddError::GbmDevice)?;
        // Only asked for the device's render node; the GPU manager opens its
        // own display for the renderer.
        let drm_render_node = {
            let egl_display = unsafe { EGLDisplay::new(gbm_device.clone()) }
                .map_err(DeviceAddError::EglDisplay)?;
            EGLDevice::device_for_display(&egl_display)
                .ok()
                .and_then(|device| device.try_get_render_node().ok().flatten())
        };
        let render_node = drm_render_node.unwrap_or(node);

        self.backend_data
            .gpu_manager
            .as_mut()
            .add_node(render_node, gbm_device.clone())
            .map_err(DeviceAddError::AddNode)?;
        // The renderer is created here rather than on first use: a GPU whose
        // renderer cannot be created must not be kept.
        let software_rendering = match self.backend_data.gpu_manager.single_renderer(&render_node) {
            // Only a software rasterizer is capped; hardware GPUs report
            // their model in GL_RENDERER, so they always take the uncapped
            // path.
            Ok(mut renderer) => is_software_renderer(renderer.as_mut()),
            Err(err) => {
                self.backend_data
                    .gpu_manager
                    .as_mut()
                    .remove_node(&render_node);
                return Err(DeviceAddError::Renderer(err.to_string()));
            }
        };

        let registration_token = self
            .loop_handle
            .insert_source(
                notifier,
                move |event, metadata, data: &mut State<_>| match event {
                    DrmEvent::VBlank(crtc) => {
                        let meta = metadata.expect("VBlank events must have metadata");
                        data.on_vblank(node, crtc, meta);
                    }
                    DrmEvent::Error(error) => {
                        error!("{:?}", error);
                    }
                },
            )
            .unwrap();

        let gbm_allocator = GbmAllocator::new(
            gbm_device.clone(),
            GbmBufferFlags::RENDERING | GbmBufferFlags::SCANOUT,
        );

        info!(%node, %render_node, software_rendering, "GPU added");
        self.backend_data.gpus.insert(
            node,
            GpuData {
                registration_token,
                gbm_device,
                gbm_allocator,
                drm_device: drm,
                drm_scanner: DrmScanner::new(),
                non_desktop_connectors: Vec::new(),
                render_node,
                surfaces: HashMap::new(),
                active_leases: Vec::new(),
                software_rendering,
            },
        );

        Ok(())
    }

    /// Adds a GPU other than the render GPU, found at startup, plugged in
    /// later, or given its first display. Its outputs are composited on the
    /// render GPU and copied over.
    ///
    /// Returns the GPU's primary node when it was added. A GPU that is
    /// already open (the render GPU is in the udev device list too) or fails
    /// to open is skipped: the session goes on without its outputs. One with
    /// no connected display is left closed until a display connects to it
    /// (a udev change event): a context held open on an unused GPU keeps its
    /// driver busy for nothing, through suspend and hibernation too.
    fn secondary_device_added(&mut self, device_id: libc::dev_t, path: &Path) -> Option<DrmNode> {
        let node = match DrmNode::from_dev_id(device_id) {
            Ok(node) => node,
            Err(err) => {
                warn!(device_id, ?path, "Skipping a GPU with no DRM node: {err}");
                return None;
            }
        };
        if self.backend_data.gpus.contains_key(&node) {
            return None;
        }
        if connected_connectors(Path::new(SYSFS_DRM), path).is_empty() {
            info!(%node, ?path, "Leaving a GPU with no connected display closed");
            return None;
        }
        match self.device_added(node, path) {
            Ok(()) => Some(node),
            Err(err) => {
                warn!(%node, ?path, "Skipping a GPU that failed to open: {err}");
                None
            }
        }
    }

    fn device_changed(&mut self, node: DrmNode, updates: OutputUpdates) {
        let device = if let Some(device) = self.backend_data.gpus.get_mut(&node) {
            device
        } else {
            return;
        };

        for event in device
            .drm_scanner
            .scan_connectors(&device.drm_device)
            .unwrap_or_default()
        {
            match event {
                DrmScanEvent::Connected {
                    connector,
                    crtc: Some(crtc),
                } => self.connector_connected(node, connector, crtc, updates),
                DrmScanEvent::Disconnected {
                    connector,
                    crtc: Some(crtc),
                } => self.connector_disconnected(node, connector, crtc, updates),
                _ => {}
            }
        }
    }

    fn device_removed(&mut self, node: DrmNode) {
        if node == self.backend_data.primary_node {
            // Flutter and every composite run on the render GPU: there is
            // nothing to fall back to. Its outputs go with their connectors.
            error!(%node, "The render GPU was removed; its outputs stay dark");
            return;
        }
        let device = if let Some(device) = self.backend_data.gpus.get_mut(&node) {
            device
        } else {
            return;
        };
        info!(%node, "GPU removed");

        let crtcs: Vec<_> = device
            .drm_scanner
            .crtcs()
            .map(|(info, crtc)| (info.clone(), crtc))
            .collect();

        for (connector, crtc) in crtcs {
            self.connector_disconnected(node, connector, crtc, OutputUpdates::Immediate);
        }

        // drop the backends on this side
        if let Some(backend_data) = self.backend_data.gpus.remove(&node) {
            self.backend_data
                .gpu_manager
                .as_mut()
                .remove_node(&backend_data.render_node);

            self.loop_handle.remove(backend_data.registration_token);
        }
        self.backend_data.render_scheduled.remove(&node);
        self.backend_data.software_throttled_nodes.remove(&node);
    }

    fn on_vblank(&mut self, node: DrmNode, crtc: crtc::Handle, meta: DrmEventMetadata) {
        // The flip that completed carried the game content queued with it:
        // answer its presentation feedback with the hardware timestamp.
        let queued = self
            .backend_data
            .gpus
            .get_mut(&node)
            .and_then(|gpu| gpu.surfaces.get_mut(&crtc))
            .map(|surface| {
                (
                    std::mem::take(&mut surface.queued_presentation),
                    surface.compositor.vrr_enabled(),
                )
            });
        if let Some((queued, vrr)) = queued.filter(|(queued, _)| !queued.is_empty()) {
            let output = self.output_for_crtc(node, crtc);
            let (time, hw_clock) = match meta.time {
                DrmEventTime::Monotonic(time) if !time.is_zero() => (time, true),
                _ => (Duration::from(self.clock.now()), false),
            };
            let hw_flags = if hw_clock {
                wp_presentation_feedback::Kind::HwClock
                    | wp_presentation_feedback::Kind::HwCompletion
            } else {
                wp_presentation_feedback::Kind::empty()
            };
            let refresh = output
                .as_ref()
                .map(|output| output_refresh(output, vrr))
                .unwrap_or(Refresh::Unknown);
            present_callbacks(
                queued
                    .into_iter()
                    .map(|(callback, flags)| (callback, flags | hw_flags)),
                output.as_ref(),
                time,
                refresh,
                u64::from(meta.sequence),
            );
        }

        // Acknowledge the frame submitted on the CRTC that fired, even when we
        // don't render it (e.g. the slower CRTC of a node).
        let color_gains = self.backend_data.shown_color_gains();
        if let Some(gpu_data) = self.backend_data.gpus.get_mut(&node) {
            if let Some(surface) = gpu_data.surfaces.get_mut(&crtc) {
                let _ = surface.compositor.frame_submitted();
                // The flip completed: the output may render again.
                surface.frame_pending = false;
                // A Night Light table held back by the flip goes in now; the
                // frame waiting for this vblank follows at the next one.
                flush_gamma(surface, color_gains, CommitMode::Flip);
                surface.last_vblank = Some(Instant::now());
                // Instrumentation: a completed flip is a presented frame. When
                // it carried a game surface, report how long it took to present
                // and how far apart gaming frames are (the achieved pace). A
                // non-gaming frame ends the current gaming streak so the next
                // one starts its interval count fresh.
                match surface.last_queue.take() {
                    Some((queued_at, true, planes)) => {
                        let now = Instant::now();
                        let since_previous = surface.last_gaming_present.replace(now);
                        debug!(
                            primary_scanout = planes.primary_scanout,
                            overlays = planes.overlays,
                            "game present: {:?} after queue, {:?} since previous",
                            now.saturating_duration_since(queued_at),
                            since_previous.map(|previous| now.saturating_duration_since(previous)),
                        );
                    }
                    Some((_, false, _)) => surface.last_gaming_present = None,
                    None => {}
                }
            }
        }

        // The pacing CRTC's page-flip vblank is the primary vsync source: while
        // the shell is presenting, its batons are delivered in step with the
        // panel instead of a drifting timer. Only this CRTC delivers; the
        // Flutter context is shared, so bouncing every output would tick it
        // more than once per frame.
        if self
            .backend_data
            .pacing_crtc
            .is_some_and(|(_, pace_node, pace_crtc)| pace_node == node && pace_crtc == crtc)
        {
            let vblank = match meta.time {
                DrmEventTime::Monotonic(time) if !time.is_zero() => time,
                _ => Duration::from(self.clock.now()),
            };
            self.backend_data.vsync_clock.presented(vblank);
            self.deliver_vsync_tick(vblank);
        }

        // A game on this output is paced by this output's own flips: its frame
        // callbacks go out when the frame it committed was presented, not on
        // another monitor's vblank, which would beat against this refresh.
        self.send_game_frame_callbacks(node, crtc);

        // Each DRM node renders its own surfaces, driven by its fastest CRTC.
        // This keeps nodes that don't own the globally fastest output alive.
        // Another CRTC repaints itself when a composite was held back by its
        // pending flip.
        let fastest = self
            .backend_data
            .highest_hz_crtc
            .get(&node)
            .is_some_and(|&(_, fastest_crtc)| fastest_crtc == crtc);
        if fastest {
            self.render(node, None);
        } else if self
            .backend_data
            .gpus
            .get(&node)
            .and_then(|gpu| gpu.surfaces.get(&crtc))
            .is_some_and(|surface| surface.redraw_requested)
        {
            self.render_surface(node, crtc);
        }

        // The Flutter context is shared among all outputs, so its batons are
        // delivered once per frame from the pacing CRTC's vblank, above. A
        // frame with no damage produces no flip, and therefore no vblank, so
        // the timer (`on_vsync_timer`) covers a static scene instead of flips
        // driving baton delivery.
        self.sync_vsync_timer();
    }

    /// Whether the DRM device that owns the pacing output is usable: the seat
    /// session is active and the device was not paused.
    fn pacing_device_active(&self) -> bool {
        let Some((_mhz, node, _crtc)) = self.backend_data.pacing_crtc else {
            return false;
        };
        self.backend_data
            .gpus
            .get(&node)
            .map(|gpu| gpu.drm_device.is_active())
            .unwrap_or(false)
    }

    /// Delivers one vsync to Flutter and to Wayland clients: drains the pending
    /// Flutter batons, then sends the surface frame callbacks and the cursor's.
    ///
    /// `vblank` is the pacing output's vblank this tick stands for, on
    /// `CLOCK_MONOTONIC`. A refresh already delivered, by the timer or a flip,
    /// is not delivered again ([`VsyncClock::claim`]). It does not render:
    /// presenting is the on-demand
    /// [`State::request_render`] path.
    fn deliver_vsync_tick(&mut self, vblank: Duration) {
        // The timer and the flips can both name this refresh; Flutter gets one
        // vsync for it.
        if !self.backend_data.vsync_clock.claim(vblank) {
            debug!(?vblank, "vsync: refresh already delivered");
            return;
        }
        // The frame callbacks below answer whatever asked for this frame.
        self.backend_data.vsync_wanted = false;

        if self.backend_data.pacing_crtc.is_none() {
            return;
        }
        let interval = self.backend_data.vsync_clock.interval();

        // While active games cover every output, nothing the shell draws can
        // be seen: hold its vsync batons so Flutter produces no frames (no
        // raster, no composite competing with the game for the GPU). Commits
        // of background windows would otherwise keep it rendering. Leaving
        // gaming mode, or locking, makes the shell visible again and the
        // next tick releases the held baton.
        let shell_hidden = self.shell_hidden_by_games();
        if shell_hidden != self.backend_data.shell_paused_for_games {
            self.backend_data.shell_paused_for_games = shell_hidden;
            if shell_hidden {
                info!("Shell rendering paused: active games cover every output");
            } else {
                info!("Shell rendering resumed");
            }
        }
        if !shell_hidden {
            let drained: Vec<_> = std::mem::take(&mut self.batons);
            for baton in drained {
                let _ = self.flutter_engine().on_vsync_at(baton, vblank, interval);
            }
        }
        let frame_timestamp = self.frame_timestamp_millis();
        // Game-mode surfaces follow their own output's vblank
        // (`send_game_frame_callbacks`), not the pacing CRTC's. The others go
        // at the pace of what the shell displays (`crate::surface_pacing`).
        let game_surfaces = self.all_game_mode_surfaces();
        let sent = self.send_paced_frame_callbacks(&game_surfaces);
        // Shell-drawn surfaces reach the panel through the Flutter frame; their
        // presentation feedback is answered with their frame callbacks: as
        // presented on the pacing output when shown, discarded when hidden.
        let mut presentation = Vec::new();
        let mut discarded = Vec::new();
        for (surface, shown) in &sent {
            if *shown {
                take_presentation_callbacks(surface, &mut presentation);
            } else {
                take_presentation_callbacks(surface, &mut discarded);
            }
        }
        for callback in discarded {
            callback.discarded();
        }
        if !presentation.is_empty() {
            let output = self
                .backend_data
                .pacing_crtc
                .and_then(|(_, node, crtc)| self.output_for_crtc(node, crtc));
            let refresh = output
                .as_ref()
                .map(|output| output_refresh(output, false))
                .unwrap_or(Refresh::Unknown);
            present_callbacks(
                presentation
                    .into_iter()
                    .map(|callback| (callback, wp_presentation_feedback::Kind::Vsync)),
                output.as_ref(),
                vblank,
                refresh,
                0,
            );
        }
        let cursor_status = {
            let cursor_image_status = self.cursor_image_status.lock().unwrap();

            match *cursor_image_status {
                CursorImageStatus::Surface(ref surface) if !surface.alive() => {
                    CursorImageStatus::default_named()
                }
                ref status => status.clone(),
            }
        };

        if let CursorImageStatus::Surface(wl_surface) = cursor_status {
            send_frames_surface_tree(&wl_surface, frame_timestamp)
        }
    }

    /// The output driven by `crtc` on `node`, if it is mapped.
    fn output_for_crtc(&self, node: DrmNode, crtc: crtc::Handle) -> Option<Output> {
        self.space
            .outputs()
            .find(|output| {
                output
                    .user_data()
                    .get::<UdevOutputId>()
                    .is_some_and(|id| id.device_id == node && id.crtc == crtc)
            })
            .cloned()
    }

    /// Whether an activated game covers every output, so no shell pixel is
    /// visible anywhere. The game is only activated once the shell's zoom
    /// route completed, and never while locked (the lock screen is Flutter).
    fn shell_hidden_by_games(&self) -> bool {
        let mut outputs = self.space.outputs().peekable();
        outputs.peek().is_some()
            && outputs.all(|output| {
                !self
                    .game_mode_surfaces_for_output(&output.name())
                    .is_empty()
            })
    }

    /// Every game-mode surface, on any output.
    fn all_game_mode_surfaces(&self) -> Vec<WlSurface> {
        let names: Vec<String> = self.space.outputs().map(|output| output.name()).collect();
        names
            .iter()
            .flat_map(|name| self.game_mode_surfaces_for_output(name))
            .collect()
    }

    /// Sends the frame callbacks of the game-mode surfaces shown on the output
    /// driven by `crtc`.
    ///
    /// Called from that output's vblank, so a game renders its next frame once
    /// the previous one reached the panel, in step with that panel (and with
    /// its adaptive-sync refresh) whatever the pacing CRTC is.
    fn send_game_frame_callbacks(&mut self, node: DrmNode, crtc: crtc::Handle) {
        let Some(output) = self.output_for_crtc(node, crtc) else {
            return;
        };
        let surfaces = self.game_mode_surfaces_for_output(&output.name());
        if surfaces.is_empty() {
            return;
        }
        let frame_timestamp = self.frame_timestamp_millis();
        for surface in &surfaces {
            send_frames_surface_tree(surface, frame_timestamp);
        }
    }

    /// Fallback for game outputs that went a whole refresh without a flip: a
    /// commit with no damage presents nothing, and the game must not wait on
    /// a vblank that never comes.
    fn send_stale_game_frame_callbacks(&mut self, now: Instant, slack: Duration) {
        let mut stale = Vec::new();
        for output in self.space.outputs() {
            let Some(id) = output.user_data().get::<UdevOutputId>() else {
                continue;
            };
            let Some(gpu) = self.backend_data.gpus.get(&id.device_id) else {
                continue;
            };
            if !gpu.drm_device.is_active() {
                continue;
            }
            let Some(surface) = gpu.surfaces.get(&id.crtc) else {
                continue;
            };
            let refresh_mhz = output
                .current_mode()
                .map(|mode| mode.refresh)
                .unwrap_or(60_000)
                .max(1) as u64;
            let interval = Duration::from_nanos(1_000_000_000_000 / refresh_mhz);
            let due = surface
                .last_vblank
                .is_none_or(|last| now.saturating_duration_since(last) >= interval + slack);
            if due {
                stale.push((id.device_id, id.crtc));
            }
        }
        for (node, crtc) in stale {
            self.send_game_frame_callbacks(node, crtc);
            // A game commit that presented nothing (no damage) still gets
            // its presentation feedback answered.
            let Some(output) = self.output_for_crtc(node, crtc) else {
                continue;
            };
            let mut callbacks = Vec::new();
            for game in self.game_mode_surfaces_for_output(&output.name()) {
                take_presentation_callbacks(&game, &mut callbacks);
            }
            if !callbacks.is_empty() {
                present_callbacks(
                    callbacks
                        .into_iter()
                        .map(|callback| (callback, wp_presentation_feedback::Kind::empty())),
                    Some(&output),
                    Duration::from(self.clock.now()),
                    output_refresh(&output, false),
                    0,
                );
            }
        }
    }

    /// Tells the game surfaces shown on this output to allocate for scanout,
    /// and the surfaces that left gaming mode to go back to the render
    /// feedback. Only acts when the set changed: entering or leaving the mode.
    fn update_game_dmabuf_feedback(
        &mut self,
        node: DrmNode,
        crtc: crtc::Handle,
        game_surfaces: &[WlSurface],
    ) {
        let Some(surface) = self
            .backend_data
            .gpus
            .get_mut(&node)
            .and_then(|gpu| gpu.surfaces.get_mut(&crtc))
        else {
            return;
        };
        if surface.scanout_feedback_surfaces == game_surfaces {
            return;
        }
        let Some(feedback) = &surface.game_feedback else {
            return;
        };
        for previous in &surface.scanout_feedback_surfaces {
            if previous.alive() && !game_surfaces.contains(previous) {
                set_surface_tree_dmabuf_feedback(previous, &feedback.render);
            }
        }
        for game in game_surfaces {
            set_surface_tree_dmabuf_feedback(game, &feedback.scanout);
        }
        debug!(
            output = %surface.name,
            games = game_surfaces.len(),
            "Game dmabuf feedback: scanout tranche sent to game surfaces"
        );
        surface.scanout_feedback_surfaces = game_surfaces.to_vec();
    }

    /// Releases a composite skipped by the software frame cap.
    ///
    /// Texture-backed (software EGL) sessions cap full-output composites to
    /// [`software_frame_interval`]; when the flip-driven loop asks for one too
    /// soon, `render_surface` records the node and returns. This renders the
    /// next allowed frame so the loop keeps flipping (and delivering batons)
    /// without free-running at raster speed.
    fn on_software_throttle_timer(&mut self) {
        self.backend_data.software_throttle_timer = None;
        let nodes: Vec<DrmNode> = self.backend_data.software_throttled_nodes.drain().collect();
        for node in nodes {
            self.render(node, None);
        }
    }

    /// Releases the held composites once [`software_frame_interval`] has
    /// elapsed since the last one, which keeps the cap exact even on virtual
    /// displays whose page flips complete immediately. One timer serves every
    /// held node: it fires at the earliest release, and a node it releases too
    /// early is held again and re-arms it.
    fn arm_software_throttle_timer(&mut self, delay: Duration) {
        let deadline = Instant::now() + delay;
        if let Some((token, armed)) = self.backend_data.software_throttle_timer {
            if armed <= deadline {
                return;
            }
            self.loop_handle.remove(token);
        }
        let token = self
            .loop_handle
            .insert_source(Timer::from_duration(delay), |_, _, state| {
                state.on_software_throttle_timer();
                TimeoutAction::Drop
            })
            .unwrap();
        self.backend_data.software_throttle_timer = Some((token, deadline));
    }

    /// Something waits for a frame: a client commit, input, or a Flutter frame
    /// that must reach the screen. It is answered by the next vsync tick.
    pub fn request_vsync(&mut self) {
        self.backend_data.vsync_wanted = true;
        self.sync_vsync_timer();
    }

    /// Whether a frame is in flight on the pacing output: its flip will report
    /// the vblank it lands on, with the kernel's timestamp.
    fn pacing_flip_pending(&self) -> bool {
        self.backend_data
            .pacing_crtc
            .and_then(|(_, node, crtc)| self.backend_data.gpus.get(&node)?.surfaces.get(&crtc))
            .is_some_and(|surface| surface.frame_pending)
    }

    /// Whether the vsync timer must run: something waits for a tick that no
    /// flip will deliver. While a flip is in flight it reports the vblank
    /// itself, so the timer does not run beside it; game surfaces keep it for
    /// their stale frame callbacks, which no shell flip covers.
    fn vsync_timer_needed(&self) -> bool {
        if self.backend_data.pacing_crtc.is_none()
            || self.idle.is_blank()
            || !self.pacing_device_active()
        {
            return false;
        }
        if !self.all_game_mode_surfaces().is_empty() {
            return true;
        }
        let waiting = self.backend_data.vsync_wanted
            || !self.batons.is_empty()
            || self.cursor_state.lock().unwrap().is_animated();
        waiting && !self.pacing_flip_pending()
    }

    /// Arms the vsync timer when it is needed and not running, and removes it
    /// when it no longer is ([`Self::vsync_timer_needed`]). Called whenever
    /// that changes: a vsync request, a Flutter baton, a render (which may
    /// have queued a flip), a flip's vblank.
    pub fn sync_vsync_timer(&mut self) {
        if self.backend_data.vsync_timer_firing {
            return;
        }
        let needed = self.vsync_timer_needed();
        match (needed, self.backend_data.vsync_timer.is_some()) {
            (true, false) => {
                let delay = self.until_vsync_deadline();
                self.backend_data.vsync_timer = self
                    .loop_handle
                    .insert_source(
                        Timer::from_duration(delay),
                        |_, _, data: &mut State<DrmBackend>| data.on_vsync_timer(),
                    )
                    .ok();
            }
            (false, true) => {
                if let Some(token) = self.backend_data.vsync_timer.take() {
                    self.loop_handle.remove(token);
                }
            }
            _ => {}
        }
    }

    /// How long until the timer should act ([`VsyncClock::timer_deadline`]).
    fn until_vsync_deadline(&mut self) -> Duration {
        let now = Duration::from(self.clock.now());
        self.backend_data
            .vsync_clock
            .timer_deadline(now)
            .saturating_sub(now)
    }

    /// The vsync timer: delivers the pacing output's vblanks that no flip
    /// reports (a frame with no damage flips nothing), just after the vblanks
    /// the flips' timestamps predict ([`VsyncClock`]). It keeps running only
    /// while [`Self::vsync_timer_needed`]: an idle desktop, or one whose
    /// frames all flip, is not woken by it.
    fn on_vsync_timer(&mut self) -> TimeoutAction {
        self.backend_data.vsync_timer_firing = true;
        let action = self.vsync_timer_tick();
        self.backend_data.vsync_timer_firing = false;
        if matches!(action, TimeoutAction::Drop) {
            self.backend_data.vsync_timer = None;
        }
        action
    }

    fn vsync_timer_tick(&mut self) -> TimeoutAction {
        if !self.vsync_timer_needed() {
            return TimeoutAction::Drop;
        }

        self.send_stale_game_frame_callbacks(Instant::now(), Duration::from_millis(2));

        // An animated theme cursor changes with time alone; with on-demand
        // rendering nothing else would composite its next frame.
        if self.cursor_state.lock().unwrap().is_animated() {
            self.backend_data.vsync_wanted = true;
            idle_request_render(self);
        }

        let now = Duration::from(self.clock.now());
        let flip_pending = self.pacing_flip_pending();
        if let Some(vblank) = self
            .backend_data
            .vsync_clock
            .timer_vblank(now, flip_pending)
        {
            self.deliver_vsync_tick(vblank);
        }

        if !self.vsync_timer_needed() {
            return TimeoutAction::Drop;
        }
        TimeoutAction::ToDuration(self.until_vsync_deadline())
    }

    // If crtc is `Some()`, render it, else render all crtcs
    fn render(&mut self, node: DrmNode, crtc: Option<crtc::Handle>) {
        //let primary_gpu = self.backend_data.primary_gpu;

        let device_backend = match self.backend_data.gpus.get_mut(&node) {
            Some(backend) => backend,
            None => {
                error!("Trying to render on non-existent backend {}", node);
                return;
            }
        };

        if let Some(crtc) = crtc {
            self.render_surface(node, crtc);
        } else {
            let crtcs: Vec<_> = device_backend.surfaces.keys().copied().collect();
            for crtc in crtcs {
                self.render_surface(node, crtc);
            }
        };
        // A flip queued on the pacing output now delivers the next tick; a
        // render that queued none leaves it to the timer.
        self.sync_vsync_timer();
    }

    // TODO: I don't think this method should be here.
    // It should probably be in GpuData or SurfaceData.
    pub fn render_surface(&mut self, node: DrmNode, crtc: crtc::Handle) {
        if self.idle.is_blank() {
            // Outputs are powered down for the screensaver; rendering (and
            // the frame callback that would revive them) is suspended.
            return;
        }

        // While the seat session is paused the KMS device rejects every commit.
        // Retrying would spin on failed renders (and flood the log), so leave
        // the output alone until the session resumes.
        let gpu_active = self
            .backend_data
            .gpus
            .get(&node)
            .map(|gpu| gpu.drm_device.is_active())
            .unwrap_or(false);
        if !gpu_active {
            return;
        }

        // A frame is already in flight on this output. Rendering again would
        // only queue a second flip that the vblank coalesces away, and every
        // pointer motion would pay for a full render. The next `on_vblank`
        // repaints with the latest state, cursor included.
        let Some(surface) = self
            .backend_data
            .gpus
            .get_mut(&node)
            .and_then(|gpu| gpu.surfaces.get_mut(&crtc))
        else {
            return;
        };
        if surface.frame_pending {
            surface.redraw_requested = true;
            return;
        }
        surface.redraw_requested = false;

        // Resolve the output and, when it mirrors another monitor, the
        // source's Flutter view. This reads the whole `State`, so it must
        // happen before the GPU state is borrowed mutably below.
        let Some(output) = self.output_for_crtc(node, crtc) else {
            return;
        };

        // A game-mode surface belongs to the output the shell placed its tile
        // on: rendering it on every output would duplicate the game on the
        // other monitors. Capture readback already scopes the same way. Read it
        // before the renderer takes a mutable borrow of the backend.
        let output_name = output.name();
        let game_surfaces = self.game_mode_surfaces_for_output(&output_name);
        let had_game_surfaces = !game_surfaces.is_empty();
        self.update_game_dmabuf_feedback(node, crtc, &game_surfaces);

        // A mirroring output presents the source monitor's Flutter frame,
        // scaled to its own geometry; otherwise it presents its own view.
        let mirror_source = self.mirror_source(&output);
        let slot_view_id = match &mirror_source {
            Some(source) => view_id_for_output(source),
            None => view_id_for_output(&output),
        };

        // Read the latest Flutter frame before borrowing the GPU state: the
        // software cap below needs it, and the no-frame path needs the
        // renderer afterwards.
        let frame = slot_view_id.and_then(|view_id| {
            self.flutter_engine
                .as_mut()
                .unwrap()
                .views_management
                .views
                .get(&view_id)
                .and_then(|view| view.presented_frame())
        });

        // Software EGL (llvmpipe/swrast) cannot afford a full-output composite
        // at raster speed, and a virtual display can complete page flips
        // faster than the panel, which lets the flip-driven loop free-run.
        // Cap composites on a software renderer; the throttle timer releases
        // the skipped one so the loop keeps flipping and Flutter keeps
        // receiving its batons.
        // Every output is composited on the render GPU: its rasterizer is the
        // one that pays, whatever GPU drives the output; a software output
        // GPU also pays for the copy it receives.
        let software_rendering = [node, self.backend_data.primary_node]
            .iter()
            .filter_map(|node| self.backend_data.gpus.get(node))
            .any(|gpu| gpu.software_rendering);
        if software_rendering {
            let interval = *self
                .backend_data
                .software_frame_interval
                .get_or_insert_with(software_frame_interval);
            let last_composite = self
                .backend_data
                .gpus
                .get(&node)
                .and_then(|gpu| gpu.surfaces.get(&crtc))
                .and_then(|surface| surface.last_composite);
            if let Some(remaining) = last_composite
                .map(|last| interval.saturating_sub(last.elapsed()))
                .filter(|remaining| !remaining.is_zero())
            {
                self.backend_data.software_throttled_nodes.insert(node);
                self.arm_software_throttle_timer(remaining);
                return;
            }
            self.backend_data.software_throttled_nodes.remove(&node);
        }

        let Some(render_node) = self.backend_data.render_node() else {
            return;
        };
        let DrmBackend {
            gpus, gpu_manager, ..
        } = &mut *self.backend_data;
        let Some(gpu_data) = gpus.get_mut(&node) else {
            error!("Trying to render without gpu_data {}", node);
            return;
        };
        let target_node = gpu_data.render_node;
        let Some(surface) = gpu_data.surfaces.get_mut(&crtc) else {
            return;
        };
        // Composited on the render GPU; an output of another GPU receives a
        // copy of the composite.
        let mut renderer =
            match gpu_manager.renderer(&render_node, &target_node, surface.compositor.format()) {
                Ok(renderer) => renderer,
                Err(err) => {
                    warn!(output = %surface.name, "No renderer for this output: {err}");
                    return;
                }
            };
        let renderer = &mut renderer;

        let Some(frame) = frame else {
            debug!("Flutter hasn't rendered anything yet.");
            // Flutter hasn't rendered anything yet. Render a solid color to schedule the next VBLANK.
            if let Err(err) = initial_render(surface, renderer) {
                warn!(output = %surface.name, "Failed to render the initial frame: {err}");
            }
            return;
        };

        // The selection overlay only appears on the output the screenshot
        // session attached to; on the others the pointer never goes.
        let capture_overlay = self
            .capture_state
            .session
            .as_ref()
            .filter(|session| session.output.name() == output.name());
        let recording_chip = self
            .capture_state
            .recording_session
            .as_ref()
            .filter(|recording| recording.output_name() == output.name())
            .map(|recording| recording.chip_data());

        let elements = get_render_elements(
            renderer,
            &output,
            &frame,
            self.space.output_geometry(&output).unwrap().to_f64(),
            self.clock.now(),
            &self.cursor_image_status,
            &self.cursor_state,
            self.pointer.current_location(),
            self.surface_id_under_cursor.is_some(),
            true,
            self.idle.dim_alpha(),
            game_surfaces.iter().collect::<Vec<_>>(),
            capture_overlay,
            recording_chip,
        );

        // A game buffer rarely has the swapchain's format (the swapchain
        // prefers 10-bit, games render 8-bit), and by default the primary
        // plane only takes an element of the same format: the game was always
        // composited ("format doesn't match"). While a game owns the output,
        // allow any format; Smithay test-commits the configuration and falls
        // back to compositing a buffer the plane rejects.
        let frame_flags = if had_game_surfaces {
            FrameFlags::DEFAULT | FrameFlags::ALLOW_PRIMARY_PLANE_SCANOUT_ANY
        } else {
            FrameFlags::DEFAULT
        };
        let rendered =
            surface
                .compositor
                .render_frame(renderer, &elements, [0.0, 0.0, 0.0, 0.0], frame_flags);

        match rendered {
            Ok(frame_result) => {
                if frame_result.is_empty {
                    // No damage: there is nothing to present. `queue_frame`
                    // would only return `EmptyFrame`; the vsync timer keeps the
                    // render loop (and Flutter) alive regardless.
                    return;
                }
                // Instrumentation: whether the display shows an element
                // directly (primary-plane scanout or an overlay plane) rather
                // than only the composited swapchain.
                let planes = QueuedPlanes {
                    primary_scanout: matches!(
                        frame_result.primary_element,
                        PrimaryPlaneElement::Element(_)
                    ),
                    overlays: frame_result.overlay_elements.len(),
                };
                // The flip cannot wait on the composite's fence itself (the
                // driver takes no in-fence, or the fence is not exportable, as
                // after a copy to another GPU): the composite must be complete
                // before it is queued, or the panel shows a partial frame.
                if frame_result.needs_sync() {
                    if let PrimaryPlaneElement::Swapchain(element) = &frame_result.primary_element {
                        if let Err(err) = element.sync.wait() {
                            warn!("error waiting for the composite to complete: {err:?}");
                        }
                    }
                }
                if let Err(err) = surface.compositor.queue_frame(None) {
                    warn!("error queueing frame: {err}");
                    return;
                }
                // Instrumentation: remember when this frame was queued and
                // whether a game surface rode it, so `on_vblank` can report the
                // presentation latency of gaming frames.
                surface.last_queue = Some((Instant::now(), had_game_surfaces, planes));
                // The game content this flip shows is answered at its vblank.
                let mut callbacks = Vec::new();
                for game in &game_surfaces {
                    take_presentation_callbacks(game, &mut callbacks);
                }
                let mut flags = wp_presentation_feedback::Kind::Vsync;
                if planes.primary_scanout {
                    flags |= wp_presentation_feedback::Kind::ZeroCopy;
                }
                surface
                    .queued_presentation
                    .extend(callbacks.into_iter().map(|callback| (callback, flags)));
                // Start the software frame cap's interval from a presented
                // frame, not from a skipped one.
                surface.last_composite = Some(Instant::now());
                // Hold off further renders until this flip's vblank.
                surface.frame_pending = true;
            }
            Err(err) => {
                eprintln!("Failed to render frame: {}", err);
            }
        }
    }

    fn schedule_initial_render(
        &mut self,
        node: DrmNode,
        crtc: crtc::Handle,
        evt_handle: LoopHandle<'static, State<DrmBackend>>,
    ) {
        let Some(render_node) = self.backend_data.render_node() else {
            return;
        };
        let DrmBackend {
            gpus, gpu_manager, ..
        } = &mut *self.backend_data;
        let Some(device) = gpus.get_mut(&node) else {
            return;
        };
        let target_node = device.render_node;
        let Some(surface) = device.surfaces.get_mut(&crtc) else {
            return;
        };

        let result =
            match gpu_manager.renderer(&render_node, &target_node, surface.compositor.format()) {
                Ok(mut renderer) => initial_render(surface, &mut renderer),
                Err(err) => {
                    warn!(output = %surface.name, "No renderer for this output: {err}");
                    return;
                }
            };

        if let Err(err) = result {
            match err {
                SwapBuffersError::AlreadySwapped => {}
                SwapBuffersError::TemporaryFailure(err) => {
                    // TODO dont reschedule after 3(?) retries
                    warn!("Failed to submit page_flip: {}", err);
                    let handle = evt_handle.clone();
                    evt_handle
                        .insert_idle(move |data| data.schedule_initial_render(node, crtc, handle));
                }
                SwapBuffersError::ContextLost(err) => panic!("Rendering loop lost: {}", err),
            }
        }
    }

    /// Applies the persisted pointing-device settings to one libinput device.
    ///
    /// Natural scrolling is set unconditionally (when the device supports it)
    /// so that turning an option off actually turns it back off. libinput
    /// inverts the reported scroll value at the source, which is what both the
    /// shell and Wayland clients then see; there is no separate shell-side
    /// inversion to do. Mice and touchpads have separate preferences.
    pub fn apply_libinput_settings(config: &MouseAndTouchpadSettings, device: &mut input::Device) {
        // Mice and touchpads have separate preferences, mirroring GNOME's
        // per-device `natural-scroll`, `accel-speed` and `accel-profile` keys
        // and libinput's own natural-scrolling defaults (mouse off, touchpad
        // on).
        let touchpad = is_touchpad(device);
        let (natural_scrolling, acceleration_profile, speed) = if touchpad {
            (
                config.touchpad_natural_scrolling,
                config.touchpad_acceleration_profile,
                config.touchpad_speed,
            )
        } else {
            (
                config.mouse_natural_scrolling,
                config.mouse_acceleration_profile,
                config.mouse_speed,
            )
        };
        if device.config_scroll_has_natural_scroll() {
            if let Err(err) = device.config_scroll_set_natural_scroll_enabled(natural_scrolling) {
                warn!(?err, device = %device.name(), "Failed to set natural scrolling");
            }
        }
        apply_acceleration_profile(device, acceleration_profile);
        if device.config_accel_is_available() {
            let speed = speed.clamp(-1.0, 1.0);
            if let Err(err) = device.config_accel_set_speed(speed) {
                warn!(?err, speed, device = %device.name(), "Failed to set pointer speed");
            }
        }
        if touchpad {
            apply_touchpad_enabled(device, config.touchpad_enabled);
            apply_click_method(device, config.touchpad_click_method);
            // Tap-to-click is a touchpad-only capability; libinput reports the
            // supported finger count (zero when the hardware cannot tap).
            if device.config_tap_finger_count() > 0 {
                if let Err(err) = device.config_tap_set_enabled(config.touchpad_tap_to_click) {
                    warn!(?err, device = %device.name(), "Failed to set tap-to-click");
                }
                if let Err(err) = device.config_tap_set_drag_enabled(config.touchpad_tap_and_drag) {
                    warn!(?err, device = %device.name(), "Failed to set tap-and-drag");
                }
                let drag_lock = if config.touchpad_drag_lock {
                    input::DragLockState::EnabledTimeout
                } else {
                    input::DragLockState::Disabled
                };
                if let Err(err) = device.config_tap_set_drag_lock_enabled(drag_lock) {
                    warn!(?err, device = %device.name(), "Failed to set drag lock");
                }
            }
            if device.config_dwt_is_available() {
                if let Err(err) =
                    device.config_dwt_set_enabled(config.touchpad_disable_while_typing)
                {
                    warn!(?err, device = %device.name(), "Failed to set disable-while-typing");
                }
            }
        }
    }

    fn apply_monitor_configuration_to_drm_surface(
        &mut self,
        name: &str,
        config: &MonitorConfiguration,
    ) {
        for (&_node, gpu_data) in &mut self.backend_data.gpus {
            for (&_handle, surface) in &mut gpu_data.surfaces {
                if surface.name == name {
                    if let Some(connector) = gpu_data
                        .drm_scanner
                        .connectors()
                        .get(&surface.connector_handle)
                    {
                        let (mode_to_use, _) = pick_mode(connector, Some(config));
                        if let Err(err) = surface.compositor.use_mode(mode_to_use) {
                            warn!("error changing mode: {err:?}");
                        }
                    }
                    return;
                }
            }
        }
    }
}

#[allow(dead_code)]
struct SurfaceData {
    name: String,
    connector_handle: connector::Handle,
    dh: DisplayHandle,
    device_id: DrmNode,
    crtc: crtc::Handle,
    render_node: DrmNode,
    global: Option<GlobalId>,
    compositor: GbmDrmCompositor,
    view_id: i64,
    /// Instrumentation: the last frame queued on this CRTC and whether a game
    /// surface rode it. Set in `render_surface`, consumed by `on_vblank` to
    /// report presentation latency for gaming frames.
    last_queue: Option<(Instant, bool, QueuedPlanes)>,
    /// Instrumentation: when the previous gaming frame was presented, to report
    /// the achieved pace.
    last_gaming_present: Option<Instant>,
    /// Whether a flip queued on this output is still awaiting its vblank.
    /// While set, rendering is skipped and the vblank repaints instead, which
    /// caps the render rate to the refresh and keeps pointer motion cheap.
    frame_pending: bool,
    /// A composite was asked for while `frame_pending` held it back. This
    /// output's own vblank renders it, so a commit that lands during a flip is
    /// shown on the next refresh even when another CRTC drives the node.
    redraw_requested: bool,
    /// When this output's last page flip completed. Game-mode frame callbacks
    /// follow this output's vblank; the fallback timer stands in once a whole
    /// refresh passed without one.
    last_vblank: Option<Instant>,
    /// When the last frame was actually presented, used by the software frame
    /// cap. Skipped composites leave it untouched.
    last_composite: Option<Instant>,
    /// Per-surface dmabuf feedback for a game shown on this output; `None`
    /// when the output is not on the primary GPU or the table failed to build.
    game_feedback: Option<GameDmabufFeedback>,
    /// The game surfaces currently told to allocate for scanout, so they get
    /// the render feedback back once they leave gaming mode.
    scanout_feedback_surfaces: Vec<WlSurface>,
    /// Presentation feedback of the game surfaces whose content rides the
    /// flip in flight; answered with that flip's vblank timestamp.
    queued_presentation: Vec<(PresentationFeedbackCallback, wp_presentation_feedback::Kind)>,
    /// Night Light's colour lookup table on this CRTC; `None` when the CRTC
    /// has none.
    gamma: Option<super::gamma::GammaTable>,
}

impl Drop for SurfaceData {
    /// An output that goes away never presents its flip in flight: tell the
    /// clients waiting on it.
    fn drop(&mut self) {
        for (callback, _) in self.queued_presentation.drain(..) {
            callback.discarded();
        }
    }
}

/// Instrumentation: how a queued frame uses the display planes.
#[derive(Debug, Clone, Copy)]
struct QueuedPlanes {
    /// An element (a game buffer) is scanned out on the primary plane.
    primary_scanout: bool,
    /// Elements placed on overlay planes.
    overlays: usize,
}

/// The dmabuf feedback a game surface receives on one output.
struct GameDmabufFeedback {
    /// What every surface gets by default: buffers the renderer can sample.
    render: DmabufFeedback,
    /// The same, preceded by a scanout tranche of the formats this output's
    /// planes accept: a client that honours it allocates buffers the display
    /// can show directly, so the DRM compositor puts the game on a plane
    /// instead of compositing it.
    scanout: DmabufFeedback,
}

/// Builds the game feedback for an output of `node`.
///
/// The scanout tranche only lists formats the renderer can also sample, so a
/// buffer that cannot be put on a plane still has the compositing fallback.
/// Outputs of a secondary GPU get none: their buffers would have to cross
/// devices, and the default feedback already describes the primary GPU.
///
/// `render_node` is the render node of the device that drives the output
/// (`primary_gpu` is a render node too, while `scanout_node` is the device's
/// primary `card` node the planes belong to).
fn game_dmabuf_feedback(
    primary_gpu: DrmNode,
    render_node: DrmNode,
    scanout_node: DrmNode,
    render_formats: &FormatSet,
    surface: &smithay::backend::drm::DrmSurface,
) -> Option<GameDmabufFeedback> {
    if render_node != primary_gpu {
        debug!(%render_node, %primary_gpu, "No scanout dmabuf feedback: output is not on the primary GPU");
        return None;
    }
    let planes = surface.planes();
    let plane_formats = planes
        .primary
        .iter()
        .chain(planes.overlay.iter())
        .flat_map(|plane| plane.formats.iter().copied())
        .collect::<FormatSet>()
        .intersection(render_formats)
        .copied()
        .collect::<FormatSet>();
    let builder = DmabufFeedbackBuilder::new(primary_gpu.dev_id(), render_formats.iter().copied());
    let render = builder
        .clone()
        .build()
        .map_err(|err| warn!("Failed to build render dmabuf feedback: {err}"))
        .ok()?;
    let scanout = builder
        .add_preference_tranche(
            scanout_node.dev_id(),
            zwp_linux_dmabuf_feedback_v1::TrancheFlags::Scanout,
            plane_formats,
            4u32..=6,
        )
        .build()
        .map_err(|err| warn!("Failed to build scanout dmabuf feedback: {err}"))
        .ok()?;
    Some(GameDmabufFeedback { render, scanout })
}

/// Moves the presentation feedback requested by the committed state of every
/// surface of the tree rooted at `surface` into `callbacks`.
fn take_presentation_callbacks(
    surface: &WlSurface,
    callbacks: &mut Vec<PresentationFeedbackCallback>,
) {
    with_surface_tree_downward(
        surface,
        (),
        |_, _, _| TraversalAction::DoChildren(()),
        |_, states, _| {
            callbacks.extend(
                states
                    .cached_state
                    .get::<PresentationFeedbackCachedState>()
                    .current()
                    .callbacks
                    .drain(..),
            );
        },
        |_, _, _| true,
    );
}

/// Answers presentation feedback as presented on `output` at `time`
/// (monotonic), or as discarded when there is no output to report.
fn present_callbacks(
    callbacks: impl IntoIterator<Item = (PresentationFeedbackCallback, wp_presentation_feedback::Kind)>,
    output: Option<&Output>,
    time: Duration,
    refresh: Refresh,
    sequence: u64,
) {
    for (callback, flags) in callbacks {
        match output {
            Some(output) => callback.presented(output, time, refresh, sequence, flags),
            None => callback.discarded(),
        }
    }
}

/// The refresh reported with presentation feedback for `output`: its mode's
/// interval, as the fastest rate when adaptive sync lets the panel wait.
fn output_refresh(output: &Output, variable: bool) -> Refresh {
    let Some(mhz) = output
        .current_mode()
        .map(|mode| mode.refresh)
        .filter(|mhz| *mhz > 0)
    else {
        return Refresh::Unknown;
    };
    let interval = Duration::from_nanos(1_000_000_000_000 / mhz as u64);
    if variable {
        Refresh::variable(interval)
    } else {
        Refresh::fixed(interval)
    }
}

/// Sends `feedback` to every surface of the tree rooted at `surface` that
/// asked for per-surface feedback. Unchanged feedback is not resent.
fn set_surface_tree_dmabuf_feedback(surface: &WlSurface, feedback: &DmabufFeedback) {
    with_surface_tree_downward(
        surface,
        (),
        |_, _, _| TraversalAction::DoChildren(()),
        |_, states, _| {
            if let Some(state) = SurfaceDmabufFeedbackState::from_states(states) {
                state.set_feedback(feedback);
            }
        },
        |_, _, _| true,
    );
}

pub type GbmDrmCompositor = DrmCompositor<
    GbmAllocator<DrmDeviceFd>,
    GbmFramebufferExporter<DrmDeviceFd>,
    Option<OutputPresentationFeedback>,
    DrmDeviceFd,
>;

fn pick_mode(
    connector: &connector::Info,
    target: Option<&MonitorConfiguration>,
) -> (control::Mode, Option<control::Mode>) {
    let mut mode_to_use: Option<control::Mode> = None;
    let mut preferred_mode: Option<control::Mode> = None;

    for mode in connector.modes() {
        // Interlaced modes don't appear to work.
        if mode.flags().contains(ModeFlags::INTERLACE) {
            continue;
        }

        if mode.mode_type().contains(ModeTypeFlags::PREFERRED) {
            if let Some(curr) = preferred_mode {
                if curr.vrefresh() < mode.vrefresh() {
                    preferred_mode = Some(*mode);
                }
            } else {
                preferred_mode = Some(*mode);
            }
        }
        if let Some(target) = target {
            if mode.size()
                != (
                    target.mode.size.width as u16,
                    target.mode.size.height as u16,
                )
            {
                continue;
            }
            let refresh: i32 = target.mode.refresh_rate;

            // If refresh is set, only pick modes with matching refresh.
            let wl_mode = Mode::from(*mode);
            if wl_mode.refresh == refresh {
                mode_to_use = Some(*mode);
            }
        }
    }

    if mode_to_use.is_none() {
        mode_to_use = preferred_mode.or_else(|| connector.modes().first().cloned());
    }

    (mode_to_use.unwrap(), preferred_mode)
}

fn initial_render<R>(surface: &mut SurfaceData, renderer: &mut R) -> Result<(), SwapBuffersError>
where
    R: Renderer
        + ImportAll
        + smithay::backend::renderer::Bind<smithay::backend::allocator::dmabuf::Dmabuf>,
    <R as RendererSuper>::TextureId: Clone + 'static,
{
    let render = surface
        .compositor
        .render_frame::<_, TextureRenderElement<_>>(
            renderer,
            &[],
            CLEAR_COLOR,
            FrameFlags::DEFAULT,
        );
    if let Err(_err) = render {
        return Err(SwapBuffersError::TemporaryFailure(
            "Failed to render".into(),
        ));
    }

    surface.compositor.queue_frame(None)?;
    surface.compositor.reset_buffers();

    Ok(())
}

fn notify_fd() -> Result<(), Box<dyn std::error::Error>> {
    let fd = match std::env::var("NOTIFY_FD") {
        Ok(notify_fd) => notify_fd.parse()?,
        Err(std::env::VarError::NotPresent) => return Ok(()),
        Err(err) => return Err(err.into()),
    };
    std::env::remove_var("NOTIFY_FD");
    let mut notif = unsafe { File::from_raw_fd(fd) };
    notif.write_all(b"READY=1\n")?;
    Ok(())
}

/// The built-in session variables the compositor forwards to the systemd user
/// manager and the D-Bus activation environment, before the user's own.
const SESSION_IMPORTED_VARIABLES: [&str; 8] = [
    "WAYLAND_DISPLAY",
    "DISPLAY",
    // The compositor's `PATH`, so portals, xdg-autostart units and external
    // launchers see the same toolchain locations as applications Veshell
    // launches itself.
    "PATH",
    "XDG_CURRENT_DESKTOP",
    "DESKTOP_SESSION",
    "XDG_SESSION_TYPE",
    // The cursor from `theme.cursorTheme`/`theme.cursorSize`, exported by
    // `CursorStateInner` so toolkits started outside the shell match it.
    "XCURSOR_THEME",
    "XCURSOR_SIZE",
];

/// The names to import: the built-in session variables plus the user's valid
/// `environment.variables` names, so portals, xdg-autostart units and external
/// launchers observe the same environment as applications Veshell launches.
fn imported_variable_names(environment: &settings::EnvironmentSettings) -> Vec<String> {
    SESSION_IMPORTED_VARIABLES
        .iter()
        .map(|name| (*name).to_string())
        .chain(environment.variable_names().map(str::to_string))
        .collect()
}

/// Unsets variables removed from the settings in the systemd user manager.
///
/// D-Bus activation has no portable "unset": a removed variable keeps its last
/// value for D-Bus-activated services until the next session. The compositor's
/// own environment and the launch environment are computed fresh from the
/// settings, so only session-wide consumers keep the stale value.
fn spawn_environment_unset(names: &[String]) {
    if names.is_empty() {
        return;
    }

    let result = Command::new("systemctl")
        .args(["--user", "unset-environment"])
        .args(names)
        .spawn();

    match result {
        Ok(mut child) => {
            std::thread::spawn(move || {
                if let Err(err) = crate::child_process::wait(&mut child) {
                    warn!("error waiting for unset environment: {err:?}");
                }
            });
        }
        Err(err) => {
            warn!("error spawning systemctl to unset environment: {err:?}");
        }
    }
}

/// Snapshots the named variables from the compositor's environment into the
/// systemd user manager and the D-Bus activation environment.
///
/// The names are passed as positional arguments (`"$@"`), never interpolated
/// into the script, so a hand-edited `settings.json` cannot inject shell
/// syntax. `completed` is notified once the import has finished (or failed);
/// the spawn itself runs on the compositor thread so it captures the current
/// environment, but the wait happens off-thread so the first Flutter frame is
/// not blocked by external commands.
fn spawn_environment_import(names: &[String], completed: Option<channel::Sender<()>>) {
    let result = Command::new("/bin/sh")
        .arg("-c")
        .arg(
            "systemctl --user import-environment \"$@\"; \
             hash dbus-update-activation-environment 2>/dev/null && \
             dbus-update-activation-environment \"$@\"",
        )
        // `$0` for `sh -c`; `"$@"` expands to the variable names below.
        .arg("sh")
        .args(names)
        .spawn();

    match result {
        Ok(mut child) => {
            std::thread::spawn(move || {
                match crate::child_process::wait(&mut child) {
                    // Without a status, what failed still logged its own error.
                    Ok(None) => {}
                    Ok(Some(status)) => {
                        if !status.success() {
                            warn!("import environment shell exited with {status}");
                        }
                    }
                    Err(err) => {
                        warn!("error waiting for import environment shell: {err:?}");
                    }
                }
                if let Some(completed) = completed {
                    let _ = completed.send(());
                }
            });
        }
        Err(err) => {
            warn!("error spawning shell to import environment: {err:?}");
            if let Some(completed) = completed {
                let _ = completed.send(());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_touchscreen_covers_its_own_output() {
        let outputs = [
            ("HDMI-A-1".to_owned(), (600.0, 340.0)),
            ("eDP-1".to_owned(), (260.0, 174.0)),
            ("DP-1".to_owned(), (260.0, 170.0)),
        ];
        let index = |configured, size| touch_output_index(&outputs, true, configured, size);
        assert_eq!(index(Some("HDMI-A-1"), Some((260.0, 174.0))), Some(0));
        // A configured output that is not there is not replaced.
        assert_eq!(index(Some("DP-9"), Some((260.0, 174.0))), None);
        assert_eq!(index(None, Some((598.0, 338.0))), Some(0));
        assert_eq!(index(None, Some((261.0, 171.0))), Some(1));
        assert_eq!(index(None, Some((100.0, 100.0))), Some(1));
        assert_eq!(index(None, None), Some(1));
        // The panel is off.
        let monitor = &outputs[..1];
        assert_eq!(touch_output_index(monitor, true, None, None), None);
        assert_eq!(
            touch_output_index(monitor, true, None, Some((600.0, 340.0))),
            Some(0)
        );
        // A desktop.
        assert_eq!(touch_output_index(monitor, false, None, None), Some(0));
        assert_eq!(touch_output_index(&[], false, None, None), None);
    }

    /// A fake `/sys/class/drm` with the given connectors and their status,
    /// removed when dropped.
    struct FakeSysfsDrm(std::path::PathBuf);

    impl FakeSysfsDrm {
        fn new(name: &str, connectors: &[(&str, &str)]) -> Self {
            let root = std::env::temp_dir()
                .join(format!("veshell-sysfs-drm-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&root);
            for (connector, status) in connectors {
                let dir = root.join(connector);
                std::fs::create_dir_all(&dir).unwrap();
                std::fs::write(dir.join("status"), format!("{status}\n")).unwrap();
            }
            Self(root)
        }
    }

    impl Drop for FakeSysfsDrm {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn cards(names: &[&str]) -> Vec<std::path::PathBuf> {
        names
            .iter()
            .map(|name| Path::new("/dev/dri").join(name))
            .collect()
    }

    #[test]
    fn the_gpu_driving_the_connected_panel_renders() {
        // A hybrid laptop: the panel on the iGPU (card1), the ports on both.
        let sysfs = FakeSysfsDrm::new(
            "hybrid",
            &[
                ("card0-HDMI-A-1", "connected"),
                ("card1-eDP-1", "connected"),
                ("card1-HDMI-A-2", "disconnected"),
            ],
        );
        assert_eq!(
            gpu_with_builtin_panel(&sysfs.0, &cards(&["card0", "card1"])),
            Some(Path::new("/dev/dri/card1").to_path_buf())
        );
    }

    #[test]
    fn a_closed_lid_or_a_desktop_has_no_panel_gpu() {
        let sysfs = FakeSysfsDrm::new(
            "lid",
            &[("card1-eDP-1", "disconnected"), ("card0-DP-1", "connected")],
        );
        assert_eq!(
            gpu_with_builtin_panel(&sysfs.0, &cards(&["card0", "card1"])),
            None
        );
    }

    #[test]
    fn a_gpu_without_a_connected_display_has_no_connectors() {
        // A desktop's iGPU, its ports empty, beside the dGPU driving a monitor.
        let sysfs = FakeSysfsDrm::new(
            "idle",
            &[
                ("card0-HDMI-A-1", "disconnected"),
                ("card0-DP-1", "disconnected"),
                ("card1-DP-2", "connected"),
                ("card10-DP-1", "connected"),
            ],
        );
        assert!(connected_connectors(&sysfs.0, Path::new("/dev/dri/card0")).is_empty());
        assert_eq!(
            connected_connectors(&sysfs.0, Path::new("/dev/dri/card1")),
            vec!["DP-2".to_owned()]
        );
    }

    #[test]
    fn a_card_number_is_not_a_prefix_of_another() {
        // card1's panel must not be credited to card10, nor the reverse.
        let sysfs = FakeSysfsDrm::new("prefix", &[("card10-eDP-1", "connected")]);
        assert_eq!(gpu_with_builtin_panel(&sysfs.0, &cards(&["card1"])), None);
        assert_eq!(
            gpu_with_builtin_panel(&sysfs.0, &cards(&["card1", "card10"])),
            Some(Path::new("/dev/dri/card10").to_path_buf())
        );
    }

    fn handle(raw: u32) -> crtc::Handle {
        control::from_u32(raw).expect("crtc handle must be non-zero")
    }

    #[test]
    fn per_node_maxima_and_global_pacing() {
        let outputs = [
            (0u32, handle(10), 60_000),
            (0u32, handle(11), 144_000),
            (1u32, handle(20), 75_000),
            (1u32, handle(21), 30_000),
        ];

        let (per_node, pacing) = select_pacing_crtcs(&outputs);

        assert_eq!(per_node.get(&0), Some(&(144_000, handle(11))));
        assert_eq!(per_node.get(&1), Some(&(75_000, handle(20))));
        assert_eq!(pacing, Some((144_000, 0, handle(11))));
    }

    #[test]
    fn single_node_paces_on_faster_refresh() {
        let outputs = [(0u32, handle(1), 60_000), (0u32, handle(2), 120_000)];

        let (per_node, pacing) = select_pacing_crtcs(&outputs);

        assert_eq!(per_node.len(), 1);
        assert_eq!(per_node.get(&0), Some(&(120_000, handle(2))));
        assert_eq!(pacing, Some((120_000, 0, handle(2))));
    }

    #[test]
    fn every_node_gets_its_own_fastest_even_when_not_global() {
        let outputs = [(0u32, handle(1), 144_000), (1u32, handle(2), 60_000)];

        let (per_node, pacing) = select_pacing_crtcs(&outputs);

        assert_eq!(per_node.get(&1), Some(&(60_000, handle(2))));
        assert_eq!(pacing, Some((144_000, 0, handle(1))));
    }

    #[test]
    fn ties_resolve_to_first_seen() {
        let outputs = [(0u32, handle(1), 60_000), (1u32, handle(2), 60_000)];

        let (per_node, pacing) = select_pacing_crtcs(&outputs);

        assert_eq!(per_node.get(&0), Some(&(60_000, handle(1))));
        assert_eq!(per_node.get(&1), Some(&(60_000, handle(2))));
        assert_eq!(pacing, Some((60_000, 0, handle(1))));
    }

    #[test]
    fn no_outputs_yields_no_selection() {
        let (per_node, pacing) = select_pacing_crtcs::<u32>(&[]);

        assert!(per_node.is_empty());
        assert_eq!(pacing, None);
    }

    fn rect(x: i32, y: i32, w: i32, h: i32) -> Rectangle<i32, Logical> {
        Rectangle::new((x, y).into(), (w, h).into())
    }

    #[test]
    fn placement_uses_the_rightmost_edge_not_a_width_sum() {
        // The second monitor sits at x=3000; a width sum would place the new
        // one at 1920+2560=4480, overlapping it.
        let existing = [rect(0, 0, 1920, 1080), rect(3000, 0, 2560, 1440)];

        assert_eq!(place_new_output(existing.into_iter()), (5560, 0).into());
    }

    #[test]
    fn placement_uses_the_rightmost_edge_for_stacked_outputs() {
        let existing = [rect(0, 0, 1280, 720), rect(0, 720, 1920, 1080)];

        assert_eq!(place_new_output(existing.into_iter()), (1920, 0).into());
    }

    #[test]
    fn placement_without_outputs_is_the_origin() {
        assert_eq!(place_new_output(std::iter::empty()), (0, 0).into());
    }

    #[test]
    fn imported_names_cover_the_session_variables_and_valid_user_variables() {
        let environment = settings::EnvironmentSettings {
            variables: std::collections::HashMap::from([
                ("QT_STYLE_OVERRIDE".to_string(), "Adwaita".to_string()),
                ("bad-name".to_string(), "nope".to_string()),
                ("1LEADING".to_string(), "nope".to_string()),
            ]),
        };

        let names = imported_variable_names(&environment);

        for builtin in SESSION_IMPORTED_VARIABLES {
            assert!(names.contains(&builtin.to_string()), "missing {builtin}");
        }
        assert!(names.contains(&"QT_STYLE_OVERRIDE".to_string()));
        assert!(!names.contains(&"bad-name".to_string()));
        assert!(!names.contains(&"1LEADING".to_string()));
        // Built-ins plus exactly the one valid user variable.
        assert_eq!(names.len(), SESSION_IMPORTED_VARIABLES.len() + 1);
    }

    #[test]
    fn only_master_and_access_errors_are_retried() {
        // A login-screen handoff can leave the previous master on the device;
        // these clear on their own, so the primary GPU acquisition retries.
        assert!(is_transient_drm_error(&DrmError::DrmMasterFailed));
        assert!(is_transient_drm_error(&DrmError::DeviceInactive));

        // A malformed or incompatible configuration will not fix itself.
        assert!(!is_transient_drm_error(&DrmError::UnknownCrtc(handle(1))));
        assert!(!DeviceAddError::GbmDevice(std::io::Error::other("nope")).is_transient());
    }
}
