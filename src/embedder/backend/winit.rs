use std::os::fd::OwnedFd;
use std::sync::atomic::Ordering;

use smithay::backend::allocator::dmabuf::{AnyError, Dmabuf, DmabufAllocator};
use smithay::backend::allocator::gbm::{GbmAllocator, GbmBufferFlags};
use smithay::backend::allocator::{Allocator, Fourcc, Swapchain};
use smithay::backend::egl::{self, EGLDevice};
use smithay::backend::input::{
    AbsolutePositionEvent, Event, InputEvent, KeyState, KeyboardKeyEvent, TouchEvent,
};
use smithay::backend::renderer::damage::OutputDamageTracker;
use smithay::backend::renderer::element::texture::TextureRenderElement;
use smithay::backend::renderer::gles::ffi::Gles2;
use smithay::backend::renderer::gles::{GlesRenderer, GlesTexture};
use smithay::backend::renderer::{ImportDma, ImportEgl, Offscreen};
use smithay::backend::winit::{self, WinitEvent, WinitGraphicsBackend, WinitInput};
use smithay::output::{Mode, Output, PhysicalProperties, Scale, Subpixel};
use smithay::reexports::calloop::channel::Event as CalloopEvent;
use smithay::reexports::calloop::EventLoop;
use smithay::reexports::gbm;
use smithay::reexports::wayland_server::protocol::wl_shm;
use smithay::reexports::wayland_server::Display;
use smithay::utils::{DeviceFd, Logical, Point, Transform};
use smithay::wayland::dmabuf::{
    DmabufFeedbackBuilder, DmabufGlobal, DmabufHandler, DmabufState, ImportNotifier,
};
use tracing::{error, info, warn};

use crate::flutter_engine::view::{OutputViewIdWrapper, ViewSwapchain};
use crate::flutter_engine::{EmbedderChannels, FlutterEngine};
use crate::keyboard::handle_keyboard_event;
use crate::settings::{self, MonitorConfiguration};
use crate::State;

use super::render::get_render_elements;
use super::Backend;

pub struct Winit {
    backend: WinitGraphicsBackend<GlesRenderer>,
    damage_tracker: OutputDamageTracker,
    output: Output,
    /// `None` when the winit EGL context has no DRM render node (software
    /// EGL, e.g. a VM without 3D acceleration). Flutter then renders into GL
    /// textures instead of GBM dmabufs.
    gbm_device: Option<gbm::Device<DeviceFd>>,
}

impl Backend for Winit {
    /// Winit has a single output/view, but it uses the same composite-time
    /// flip as DRM so the engine never applies an engine-global
    /// `surface_transformation` (see `surface_transformation` in
    /// `flutter_engine::callbacks`).
    const FLIP_FLUTTER_TEXTURE: bool = true;

    fn seat_name(&self) -> String {
        "winit".to_string()
    }

    fn get_session(&self) -> smithay::backend::session::libseat::LibSeatSession {
        unreachable!("Winit does not support libseat")
    }

    fn with_primary_renderer_mut<T>(
        &mut self,
        f: impl FnOnce(&mut smithay::backend::renderer::gles::GlesRenderer) -> T,
    ) -> Option<T> {
        Some(f(self.backend.renderer()))
    }

    fn new_swapchain(&mut self, width: u32, height: u32) -> ViewSwapchain {
        let dmabuf_formats = self.backend.renderer().dmabuf_formats();
        let Some(gbm_device) = self.gbm_device.as_ref() else {
            return ViewSwapchain::texture(width, height);
        };
        if dmabuf_formats.iter().next().is_none() {
            // The EGL context cannot import the dmabufs this device would
            // allocate, so keep Flutter on plain textures.
            return ViewSwapchain::texture(width, height);
        }
        let dmabuf_allocator: Box<dyn Allocator<Buffer = Dmabuf, Error = AnyError>> = {
            let gbm_allocator = GbmAllocator::new(gbm_device.clone(), GbmBufferFlags::RENDERING);
            Box::new(DmabufAllocator(gbm_allocator))
        };
        let modifiers = dmabuf_formats
            .iter()
            .map(|format| format.modifier)
            .collect::<Vec<_>>();
        ViewSwapchain::Dmabuf(Swapchain::new(
            dmabuf_allocator,
            width,
            height,
            Fourcc::Argb8888,
            modifiers,
        ))
    }

    fn new_texture(&mut self, width: u32, height: u32) -> Option<GlesTexture> {
        match self
            .backend
            .renderer()
            .create_buffer(Fourcc::Abgr8888, (width as i32, height as i32).into())
        {
            Ok(texture) => Some(texture),
            Err(err) => {
                warn!("Failed to allocate a Flutter backing texture: {err}");
                None
            }
        }
    }

    fn capture_dmabuf_setup(&mut self) -> Option<super::CaptureDmabufSetup> {
        let formats = self
            .backend
            .renderer()
            .egl_context()
            .dmabuf_texture_formats()
            .iter()
            .filter(|format| format.code == Fourcc::Abgr8888)
            .map(|format| (format.code, format.modifier))
            .collect::<Vec<_>>();
        if formats.is_empty() {
            return None;
        }
        Some(super::CaptureDmabufSetup {
            allocator: std::rc::Rc::new(self.gbm_device.as_ref()?.clone()),
            formats,
        })
    }
}

impl DmabufHandler for State<Winit> {
    fn dmabuf_state(&mut self) -> &mut DmabufState {
        self.dmabuf_state.as_mut().unwrap()
    }

    fn dmabuf_imported(
        &mut self,
        _global: &DmabufGlobal,
        dmabuf: Dmabuf,
        notifier: ImportNotifier,
    ) {
        if self
            .backend_data
            .backend
            .renderer()
            .import_dmabuf(&dmabuf, None)
            .is_ok()
        {
            let _ = notifier.successful::<State<Winit>>();
        } else {
            notifier.failed();
        }
    }
}

pub fn run_winit_backend() -> Result<(), Box<dyn std::error::Error>> {
    let mut event_loop = EventLoop::try_new().unwrap();
    let display: Display<State<Winit>> = Display::new().unwrap();
    let mut display_handle = display.handle();

    let (mut backend, winit) = winit::init::<GlesRenderer>()?;
    // Smithay's winit backend names the host window after the library; show
    // the compositor's own name instead.
    backend.window().set_title("Veshell");

    // The Flutter engine prefers rendering into dmabufs, so we need a GBM
    // allocator on the same GPU that backs the winit EGL context. Derive that
    // GPU's render node from the EGL device and open it directly.
    //
    // Software EGL (llvmpipe/swrast, as selected in a VM without 3D
    // acceleration) exposes no DRM device. That is not fatal: Flutter can
    // render into ordinary GL textures and the compositor samples those.
    // Absence of a render node therefore only downgrades the backing store.
    let (render_node, gbm_device) =
        match EGLDevice::device_for_display(backend.renderer().egl_context().display())
            .and_then(|device| device.try_get_render_node())
        {
            Ok(Some(node)) => match node.dev_path() {
                Some(path) => match std::fs::OpenOptions::new()
                    .read(true)
                    .write(true)
                    .open(&path)
                    .map_err(|err| err.to_string())
                    .and_then(|file| {
                        gbm::Device::new(DeviceFd::from(OwnedFd::from(file)))
                            .map_err(|err| err.to_string())
                    }) {
                    Ok(gbm_device) => {
                        if backend.renderer().dmabuf_formats().iter().next().is_none() {
                            warn!(
                                "The winit EGL context exposes no dmabuf formats; \
                                 falling back to texture-backed Flutter buffers"
                            );
                            (None, None)
                        } else {
                            info!(?node, "Using render node for Flutter buffers");
                            (Some(node), Some(gbm_device))
                        }
                    }
                    Err(err) => {
                        warn!(
                            path = %path.display(),
                            "Could not open the winit GBM device ({err}); \
                             falling back to texture-backed Flutter buffers"
                        );
                        (None, None)
                    }
                },
                None => {
                    warn!(
                        "The winit render node has no device path; \
                         falling back to texture-backed Flutter buffers"
                    );
                    (None, None)
                }
            },
            Ok(None) => {
                warn!(
                    "The winit EGL device has no DRM render node (software EGL?); \
                     falling back to texture-backed Flutter buffers"
                );
                (None, None)
            }
            Err(err) => {
                warn!(
                    "Could not query the winit EGL device render node ({err}); \
                     falling back to texture-backed Flutter buffers"
                );
                (None, None)
            }
        };

    let mode = Mode {
        size: backend.window_size(),
        refresh: 60_000,
    };

    let output = Output::new(
        "winit".to_string(),
        PhysicalProperties {
            size: (0, 0).into(),
            subpixel: Subpixel::Unknown,
            make: "Veshell".into(),
            model: "Winit".into(),
            serial_number: String::new(),
        },
    );
    let _global = output.create_global::<State<Winit>>(&display_handle);
    output.change_current_state(
        Some(mode),
        Some(Transform::Flipped180),
        Some(Scale::Fractional(backend.scale_factor())),
        Some((0, 0).into()),
    );
    output.set_preferred(mode);
    let damage_tracker = OutputDamageTracker::from_output(&output);

    // A texture-backed run has no GPU-allocatable dmabufs to advertise to
    // clients. Skip the global entirely instead of publishing an empty one.
    let dmabuf_state = render_node.and_then(|render_node| {
        let dmabuf_formats = backend.renderer().dmabuf_formats();
        dmabuf_formats.iter().next()?;
        let dmabuf_default_feedback =
            DmabufFeedbackBuilder::new(render_node.dev_id(), dmabuf_formats)
                .build()
                .unwrap();
        let mut dmabuf_state = DmabufState::new();
        let _dmabuf_global = dmabuf_state.create_global_with_default_feedback::<State<Winit>>(
            &display.handle(),
            &dmabuf_default_feedback,
        );
        Some(dmabuf_state)
    });

    if backend
        .renderer()
        .bind_wl_display(&display.handle())
        .is_ok()
    {
        info!("EGL hardware-acceleration enabled");
    };

    let settings_manager = settings::SettingsManager::new(
        event_loop.handle(),
        |data: &mut State<Winit>| {
            let settings = data.settings_manager.get_settings();
            // Nested backend: the environment change flag is ignored because
            // this is not a session compositor and must not touch the host
            // session's systemd/D-Bus environment.
            let _ = data.apply_veshell_settings(&settings);
        },
        |data: &mut State<Winit>, monitor_name| {
            info!("Monitor settings updated of {}", monitor_name);
            let config: MonitorConfiguration = data
                .settings_manager
                .get_monitor_configuration(monitor_name)
                .unwrap();
            if let Some(output) = data.get_output_by_name(monitor_name) {
                let any_changes =
                    data.apply_monitor_configuration_to_output(&output.clone(), config);

                if any_changes {
                    data.on_outputs_changed();
                }
            }
        },
    );

    let mut state = State::new(
        display,
        event_loop.handle(),
        Winit {
            backend,
            damage_tracker,
            output: output.clone(),
            gbm_device,
        },
        dmabuf_state,
        settings_manager,
    );
    crate::gamepad::init(&mut state);

    if let Some(monitor_setting) = state
        .settings_manager
        .get_monitor_configuration(&output.name())
    {
        state.apply_monitor_configuration_to_output(&output, monitor_setting);
    }

    state.gl = Some(Gles2::load_with(|s| unsafe {
        egl::get_proc_address(s) as *const _
    }));

    let (flutter_engine, EmbedderChannels { rx_baton }) = FlutterEngine::new(&mut state).unwrap();

    state.flutter_engine = Some(flutter_engine);

    state.map_output(&output, output.current_location());

    let view_id = state.flutter_engine_mut().add_view(0, &output);

    output
        .user_data()
        .insert_if_missing(|| OutputViewIdWrapper { view_id });

    state.on_outputs_changed();

    // Mandatory formats by the Wayland spec.
    state
        .shm_state
        .update_formats([wl_shm::Format::Argb8888, wl_shm::Format::Xrgb8888]);

    event_loop
        .handle()
        .insert_source(winit, move |event, _, data: &mut State<Winit>| {
            match event {
                WinitEvent::Resized { size, scale_factor } => {
                    let scale_changed =
                        data.backend_data.output.current_scale().fractional_scale() != scale_factor;
                    let new_scale = scale_changed.then_some(Scale::Fractional(scale_factor));

                    data.backend_data.output.change_current_state(
                        Some(Mode {
                            size,
                            refresh: 60_000,
                        }),
                        None,
                        new_scale,
                        None,
                    );

                    // The damage tracker captures the output scale/transform at
                    // creation, so it must be rebuilt when the scale changes.
                    if scale_changed {
                        data.backend_data.damage_tracker =
                            OutputDamageTracker::from_output(&data.backend_data.output);
                    }

                    data.output_layout_changed();

                    let resized_output = data.backend_data.output.clone();
                    data.flutter_engine_mut()
                        .resize_view(view_id, &resized_output)
                        .unwrap();

                    data.on_outputs_changed();
                    data.backend_data.backend.window().request_redraw();
                }
                WinitEvent::Input(event) => match event {
                    InputEvent::DeviceAdded { device: _ } => {}
                    InputEvent::DeviceRemoved { device: _ } => {}
                    InputEvent::Keyboard { event } => {
                        crate::idle::on_activity(data);
                        let keyboard = data.keyboard.clone();

                        // Ignore release events for keys that are not pressed.
                        // This can happen when using Alt+Tab to switch windows
                        // and focus the compositor. Flutter doesn't expect to
                        // receive release events for keys that are not pressed.
                        if event.state() == KeyState::Released
                            && !keyboard.pressed_keys().contains(&event.key_code())
                        {
                            info!(
                                "Ignoring key {:?} release event because it was not pressed.",
                                event.key_code()
                            );
                            return;
                        }
                        handle_keyboard_event(
                            data,
                            event.key_code(),
                            event.state(),
                            event.time(),
                            false,
                        );
                    }
                    InputEvent::PointerMotion { event } => {
                        crate::idle::on_activity(data);
                        data.on_pointer_motion::<WinitInput>(event, 0, view_id)
                    }
                    InputEvent::PointerMotionAbsolute { event } => {
                        crate::idle::on_activity(data);
                        data.on_pointer_motion_absolute::<WinitInput>(event, 0, view_id)
                    }
                    InputEvent::PointerButton { event } => {
                        crate::idle::on_activity(data);
                        data.on_pointer_button::<WinitInput>(event, 0, Some(view_id))
                    }
                    InputEvent::PointerAxis { event } => {
                        crate::idle::on_activity(data);
                        data.on_pointer_axis::<WinitInput>(event, 0, Some(view_id))
                    }
                    InputEvent::GestureSwipeBegin { event: _ } => {}
                    InputEvent::GestureSwipeUpdate { event: _ } => {}
                    InputEvent::GestureSwipeEnd { event: _ } => {}
                    InputEvent::GesturePinchBegin { event: _ } => {}
                    InputEvent::GesturePinchUpdate { event: _ } => {}
                    InputEvent::GesturePinchEnd { event: _ } => {}
                    InputEvent::GestureHoldBegin { event: _ } => {}
                    InputEvent::GestureHoldEnd { event: _ } => {}
                    InputEvent::TouchDown { event } => {
                        crate::idle::on_activity(data);
                        if let Some(location) = touch_location(data, &event) {
                            let slot = event.slot();
                            data.on_touch_down(WINIT_TOUCH, slot, location, event.time());
                            data.on_touch_frame();
                        }
                    }
                    InputEvent::TouchMotion { event } => {
                        crate::idle::on_activity(data);
                        if let Some(location) = touch_location(data, &event) {
                            let slot = event.slot();
                            data.on_touch_motion(WINIT_TOUCH, slot, location, event.time());
                            data.on_touch_frame();
                        }
                    }
                    InputEvent::TouchUp { event } => {
                        crate::idle::on_activity(data);
                        data.on_touch_up(WINIT_TOUCH, event.slot(), event.time());
                        data.on_touch_frame();
                    }
                    InputEvent::TouchCancel { event } => {
                        crate::idle::on_activity(data);
                        data.on_touch_cancel(WINIT_TOUCH, event.slot());
                    }
                    InputEvent::TouchFrame { event: _ } => {}
                    InputEvent::TabletToolAxis { event: _ } => {}
                    InputEvent::TabletToolProximity { event: _ } => {}
                    InputEvent::TabletToolTip { event: _ } => {}
                    InputEvent::TabletToolButton { event: _ } => {}
                    InputEvent::SwitchToggle { event: _ } => {}
                    InputEvent::Special(_) => {}
                },
                WinitEvent::Focus(focused) => {
                    if !focused {
                        data.release_all_keys();
                    }
                }
                WinitEvent::Redraw => {
                    let output = data.backend_data.output.clone();
                    // Every redraw repaints the whole window (buffer age 0).
                    // The Flutter frame keeps a stable damage identity, so an
                    // unchanged scene now has no damage; this loop still swaps
                    // on every redraw, and swapping a buffer nothing was drawn
                    // into loses the nested EGL surface (BAD_SURFACE, then the
                    // window stops presenting and Flutter gets no more vsync).
                    // A nested window is not a hot path: always draw it all.
                    let age = 0;
                    let geometry = match data.space.output_geometry(&output) {
                        Some(geometry) => geometry.to_f64(),
                        None => return,
                    };
                    // Read before `bind()` takes a mutable borrow of the
                    // backend.
                    let game_surfaces = data.game_mode_surfaces_for_output(&output.name());

                    let render_result = match data.backend_data.backend.bind() {
                        Ok((renderer, mut framebuffer)) => {
                            let frame = data
                                .flutter_engine
                                .as_ref()
                                .unwrap()
                                .views_management
                                .views
                                .get(&view_id)
                                .and_then(|view| view.presented_frame());

                            Some(match frame {
                                Some(frame) => {
                                    let elements = get_render_elements(
                                        renderer,
                                        &output,
                                        &frame,
                                        geometry,
                                        data.clock.now(),
                                        &data.cursor_image_status,
                                        &data.cursor_state,
                                        data.pointer.current_location(),
                                        data.surface_id_under_cursor.is_some(),
                                        <Winit as Backend>::FLIP_FLUTTER_TEXTURE,
                                        data.idle.dim_alpha(),
                                        game_surfaces.iter().collect::<Vec<_>>(),
                                        data.capture_state.session.as_ref().filter(|session| {
                                            session.output.name() == output.name()
                                        }),
                                        data.capture_state
                                            .recording_session
                                            .as_ref()
                                            .filter(|recording| {
                                                recording.output_name() == output.name()
                                            })
                                            .map(|recording| recording.chip_data()),
                                    );

                                    data.backend_data.damage_tracker.render_output(
                                        renderer,
                                        &mut framebuffer,
                                        age,
                                        &elements,
                                        [0.0, 0.0, 0.0, 0.0],
                                    )
                                }
                                // Flutter hasn't rendered anything yet: clear
                                // the window to keep the host scheduling us.
                                None => data
                                    .backend_data
                                    .damage_tracker
                                    .render_output::<TextureRenderElement<_>, _>(
                                        renderer,
                                        &mut framebuffer,
                                        age,
                                        &[],
                                        [0.0, 0.0, 0.0, 0.0],
                                    ),
                            })
                        }
                        Err(err) => {
                            error!("Failed to bind winit backend: {}", err);
                            None
                        }
                    };

                    if let Some(render_result) = render_result {
                        match render_result {
                            Ok(_) => {
                                if let Err(err) = data.backend_data.backend.submit(None) {
                                    warn!("Failed to submit winit buffer: {}", err);
                                }

                                let drained: Vec<_> = std::mem::take(&mut data.batons);
                                for baton in drained {
                                    data.flutter_engine().on_vsync(baton, 60_000).unwrap();
                                }

                                // Each client surface at the pace of what the
                                // shell displays (`crate::surface_pacing`).
                                data.send_paced_frame_callbacks(&[]);

                                data.space.refresh();
                            }
                            Err(err) => {
                                error!("Rendering error: {}", err);
                            }
                        }
                    }

                    // Ask for another redraw to keep presenting frames.
                    data.backend_data.backend.window().request_redraw();
                }
                WinitEvent::CloseRequested => {
                    data.running.store(false, Ordering::SeqCst);
                }
            };
        })?;

    event_loop
        .handle()
        .insert_source(rx_baton, move |baton, _, data| {
            if let CalloopEvent::Msg(baton) = baton {
                data.batons.push(baton);
            }
        })
        .unwrap();

    State::<Winit>::start_xwayland(&mut state);

    while state.running.load(Ordering::SeqCst) {
        let result = event_loop.dispatch(None, &mut state);

        if result.is_err() {
            state.running.store(false, Ordering::SeqCst);
        } else {
            display_handle.flush_clients().unwrap();
        }
    }

    // The terminals reopen on what they show now.
    crate::terminal::save_all(&mut state);

    // Teardown drops the state and its devices; bound it so a blocking
    // destructor cannot leave the process wedged.
    crate::arm_shutdown_watchdog();
    Ok(())
}

/// The name of the host's touchscreen. Its touches are a device of their own.
const WINIT_TOUCH: &str = "winit";

/// Where a touch in the host window is, in global compositor space.
fn touch_location(
    data: &State<Winit>,
    event: &impl AbsolutePositionEvent<WinitInput>,
) -> Option<Point<f64, Logical>> {
    let geometry = data.space.output_geometry(&data.backend_data.output)?;
    Some(geometry.loc.to_f64() + event.position_transformed(geometry.size))
}
