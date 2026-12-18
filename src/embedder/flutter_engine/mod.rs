use embedder::{
    FlutterKeyEvent, FlutterKeyEventType_kFlutterKeyEventTypeDown,
    FlutterKeyEventType_kFlutterKeyEventTypeRepeat, FlutterKeyEventType_kFlutterKeyEventTypeUp,
};
use log::debug;
use mouse_cursor::mouse_cursor_channel_method_call_handler;
use platform_channels::encodable_value::EncodableValue;
use platform_channels::standard_method_codec::StandardMethodCodec;
use serde_json::json;
use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::{c_int, c_void, CString};
use std::mem::{size_of, MaybeUninit};
use std::ops::DerefMut;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::ptr::{null, null_mut};
use std::rc::Rc;
use std::time::Duration;
use trackpad_scrolling_manager::TrackpadScrollingManager;

use smithay::backend::renderer::Texture;
use smithay::output::Output;
use smithay::reexports::calloop;
use smithay::reexports::calloop::channel::Event::Msg;
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::calloop::{Dispatcher, LoopHandle};
use smithay::utils::{Buffer as BufferCoords, Rectangle, Size};
use smithay::{
    backend::{
        egl::{
            self,
            context::{GlAttributes, GlProfile, PixelFormatRequirements},
            EGLContext,
        },
        renderer::gles::ffi::Gles2,
    },
    reexports::calloop::channel,
};

use crate::backend::Backend;
use crate::flutter_engine::callbacks::{
    gl_external_texture_frame_callback, gl_proc_resolver, platform_message_callback,
    populate_existing_damage, post_task_callback, runs_task_on_current_thread_callback,
    view_focus_change_request_callback, vsync_callback,
};
use crate::flutter_engine::embedder::{
    FlutterCompositor, FlutterCustomTaskRunners, FlutterEngineAOTData, FlutterEngineAOTDataSource,
    FlutterEngineAOTDataSourceType_kFlutterEngineAOTDataSourceTypeElfPath,
    FlutterEngineAOTDataSource__bindgen_ty_1, FlutterEngineCreateAOTData, FlutterEngineDisplay,
    FlutterEngineDisplaysUpdateType_kFlutterEngineDisplaysUpdateTypeStartup,
    FlutterEngineInitialize, FlutterEngineMarkExternalTextureFrameAvailable,
    FlutterEngineNotifyDisplayUpdate, FlutterEngineRegisterExternalTexture,
    FlutterEngineRunInitialized, FlutterEngineRunTask, FlutterEngineSendKeyEvent,
    FlutterEngineSendPointerEvent, FlutterEngineSendViewFocusEvent,
    FlutterEngineUnregisterExternalTexture, FlutterPointerEvent, FlutterRendererType_kOpenGL,
    FlutterTaskRunnerDescription, FlutterViewFocusDirection_kUndefined, FlutterViewFocusEvent,
    FlutterViewFocusState, FlutterViewFocusState_kFocused, FlutterViewFocusState_kUnfocused,
};
use crate::flutter_engine::platform_channel_callbacks::platform_channel_method_handler;
use crate::flutter_engine::platform_channels::basic_message_channel::BasicMessageChannel;
use crate::flutter_engine::platform_channels::binary_messenger_impl::BinaryMessengerImpl;
use crate::flutter_engine::platform_channels::json_message_codec::JsonMessageCodec;
use crate::flutter_engine::platform_channels::json_method_codec::JsonMethodCodec;
use crate::flutter_engine::platform_channels::message_codec::MessageCodec;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_channel::MethodChannel;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::flutter_engine::renderer::Renderer;
use crate::flutter_engine::system_platform::system_platform_channel_method_handler;
use crate::flutter_engine::task_runner::TaskRunner;
use crate::flutter_engine::text_input::{text_input_channel_method_call_handler, TextInput};
use crate::flutter_engine::view::ViewsManagement;
use crate::flutter_engine::wayland_messages::{EnvironmentVariables, MonitorsMessage, MyOutput};
use crate::gles_framebuffer_importer::{GlesFramebufferImporter, ViewTargetReleaser};
use crate::keyboard::{
    flutter_logical_key, flutter_physical_key, post_flutter_handle_key_event, VeshellKeyEvent,
};
use crate::mouse_button_tracker::MouseButtonTracker;
use crate::{
    flutter_engine::{
        callbacks::{
            clear_current, fbo_callback, make_current, make_resource_current, present_with_info,
            surface_transformation,
        },
        embedder::{
            FlutterEngine as FlutterEngineHandle, FlutterEngineGetCurrentTime,
            FlutterEngineOnVsync, FlutterEngineShutdown, FlutterOpenGLRendererConfig,
            FlutterProjectArgs, FlutterRendererConfig, FlutterRendererConfig__bindgen_ty_1,
            FLUTTER_ENGINE_VERSION,
        },
    },
    State,
};

use smithay::backend::input::KeyState;

mod callbacks;
pub mod compositor;
pub mod embedder;
mod locales;
mod mouse_cursor;
pub mod platform_channel_callbacks;
pub mod platform_channels;
mod renderer;
mod system_platform;
pub mod task_runner;
mod text_input;
pub mod trackpad_scrolling_manager;
pub mod view;
pub mod wayland_messages;
/// Wrap the handle for various safety reasons:
/// - Clone & Copy is willingly not implemented to avoid using the engine after being shut down.
/// - Send is not implemented because all its methods must be called from the thread the engine was created.
pub struct FlutterEngine<BackendData: Backend + 'static> {
    loop_handle: LoopHandle<'static, State<BackendData>>,
    pub handle: FlutterEngineHandle,
    renderer_data: RendererData,
    pub task_runner: TaskRunner,
    current_thread_id: std::thread::ThreadId,
    pub(crate) mouse_button_tracker: MouseButtonTracker,
    pub binary_messenger: Rc<RefCell<BinaryMessengerImpl>>,
    pub platform_method_channel: MethodChannel<serde_json::Value>,
    pub text_input: TextInput,
    rx_request_external_texture_name_registration_token: calloop::RegistrationToken,
    pub trackpad_scrolling_manager: TrackpadScrollingManager,
    pub views_management: ViewsManagement,
    /// The output view that currently owns platform focus, as last reported to
    /// the Flutter engine. This is the single source of truth for monitor-level
    /// focus, kept in sync by both the pointer path (compositor-driven) and the
    /// engine's `view_focus_change_request_callback` (keyboard-driven).
    focused_view_id: Option<i64>,
    /// Releases a removed view's render target, on the raster thread.
    pub(crate) view_target_releaser: ViewTargetReleaser,
}

/// I don't want people to clone it because it's UB to call [FlutterEngine::on_vsync] multiple times
/// with the same baton, which will most probably segfault.
pub struct Baton(isize);

impl<BackendData: Backend + 'static> FlutterEngine<BackendData> {
    /// Calls [method] on the shell's JSON method channel [channel], without
    /// waiting for an answer.
    pub fn invoke_json(&self, channel: &str, method: &str, payload: serde_json::Value) {
        MethodChannel::new(
            self.binary_messenger.clone(),
            channel.to_owned(),
            Rc::new(JsonMethodCodec::new()),
        )
        .invoke_method(method, Some(Box::new(payload)), None);
    }

    /// Sends [message] as it is on the shell's channel [channel], without a
    /// codec and without waiting for an answer.
    pub fn send_bytes(&self, channel: &str, message: &[u8]) {
        use platform_channels::binary_messenger::BinaryMessenger;
        self.binary_messenger
            .borrow_mut()
            .send(channel, message, None);
    }

    pub fn new(
        server_state: &mut State<BackendData>,
    ) -> Result<(Box<Self>, EmbedderChannels), Box<dyn std::error::Error>> {
        let (tx_baton, rx_baton) = channel::channel::<Baton>();
        let (tx_reschedule_task_runner_timer, rx_reschedule_task_runner_timer) =
            channel::channel::<Duration>();
        let (tx_request_external_texture_name, rx_request_external_texture_name) =
            channel::channel::<i64>();
        let (tx_external_texture_name, rx_external_texture_name) =
            channel::channel::<ExternalTexture>();

        let (tx_flutter_handled_key_event, rx_flutter_handled_key_event) =
            channel::channel::<(VeshellKeyEvent, bool, bool)>();

        let flutter_engine_channels = FlutterEngineChannels {
            tx_baton,
            tx_request_external_texture_name,
            rx_external_texture_name,
            tx_flutter_handled_key_event,
        };

        let embedder_channels = EmbedderChannels { rx_baton };

        let arch = if cfg!(target_arch = "x86_64") {
            "x64"
        } else if cfg!(target_arch = "aarch64") {
            "arm64"
        } else {
            panic!("Unsupported architecture");
        };

        // Default build is debug if not specified.
        let flutter_engine_build = option_env!("CARGO_PROFILE").unwrap_or("debug");

        let executable_path = std::fs::canonicalize("/proc/self/exe")?;

        // if the executable is in /usr/local/bin use /usr/local/share/veshell
        // Default to installed path
        let mut bundle_root = "/usr/share/veshell".to_string();
        let mut lib_path = "/usr/lib/veshell".to_string();

        if executable_path.starts_with("/usr/local/bin") {
            bundle_root = "/usr/local/share/veshell".to_string();
            lib_path = "/usr/local/lib/veshell".to_string();
        }

        let src_bundle_root = format!("src/shell/build/linux/{arch}/{flutter_engine_build}/bundle");

        // check if the src_bundle_root exists
        if option_env!("VESHELL_DATA_DIR").is_none() && Path::new(&src_bundle_root).exists() {
            debug!("override bundle_root to src/shell/build/linux/{arch}/{flutter_engine_build}/bundle");
            // override bundle_root to source
            bundle_root = src_bundle_root.clone();
            lib_path = format!("{src_bundle_root}/lib");
        }

        if let Some(installed_lib_path) = option_env!("VESHELL_LIB_DIR") {
            lib_path = installed_lib_path.to_owned();
        }
        let data_path = option_env!("VESHELL_DATA_DIR")
            .map(str::to_owned)
            .unwrap_or_else(|| format!("{bundle_root}/data"));

        let host = "127.0.0.1";
        let socket_number: i32 = server_state
            .wayland_socket_name
            .as_deref()
            .and_then(|s| s.split('-').next_back())
            .and_then(|s| s.parse().ok())
            .unwrap_or(0);
        debug!("ECHO SOCKET NAME {:?}", socket_number);
        let port = 12345 + socket_number;
        propagate_vm_service(host, port)?;
        let assets_path = CString::new(format!("{data_path}/flutter_assets"))?;
        let icu_data_path = CString::new(format!("{data_path}/icudtl.dat"))?;
        let executable_path = CString::new(executable_path.as_os_str().as_bytes())?;
        let observatory_host = CString::new(format!("--vm-service-host={}", host))?;
        let observatory_port = CString::new(format!("--vm-service-port={}", port))?;
        let disable_service_auth_codes = CString::new("--disable-service-auth-codes")?;

        let renderer_choice = Renderer::from_env();
        let renderer_switches = renderer_choice
            .engine_switches()
            .iter()
            .map(|switch| CString::new(*switch))
            .collect::<Result<Vec<_>, _>>()?;
        let mut command_line_argv = vec![
            executable_path.as_ptr(),
            observatory_host.as_ptr(),
            observatory_port.as_ptr(),
            disable_service_auth_codes.as_ptr(),
        ];
        command_line_argv.extend(renderer_switches.iter().map(|switch| switch.as_ptr()));

        let elf_path = CString::new(format!("{lib_path}/libapp.so"))?;
        let mut aot_data: FlutterEngineAOTData = null_mut();

        if flutter_engine_build != "debug" {
            let aot_data_source = FlutterEngineAOTDataSource {
                type_: FlutterEngineAOTDataSourceType_kFlutterEngineAOTDataSourceTypeElfPath,
                __bindgen_anon_1: FlutterEngineAOTDataSource__bindgen_ty_1 {
                    elf_path: elf_path.as_ptr(),
                },
            };
            let result = unsafe {
                FlutterEngineCreateAOTData(&aot_data_source as *const _, &mut aot_data as *mut _)
            };
            if result != 0 {
                return Err(format!("Could not create AOT data, error {result}").into());
            }
        }

        server_state
            .backend_data
            .with_primary_renderer_mut(|renderer| {
                // We need a pointer to the memory location before initializing the struct.
                let mut this = Box::new(MaybeUninit::<Self>::uninit());

                let task_runner_description = FlutterTaskRunnerDescription {
                    struct_size: size_of::<FlutterTaskRunnerDescription>(),
                    user_data: this.deref_mut() as *const _ as *mut _,
                    runs_task_on_current_thread_callback: Some(
                        runs_task_on_current_thread_callback::<BackendData>,
                    ),
                    post_task_callback: Some(post_task_callback::<BackendData>),
                    identifier: 1,
                    destruction_callback: None,
                };

                let task_runners = FlutterCustomTaskRunners {
                    struct_size: size_of::<FlutterCustomTaskRunners>(),
                    platform_task_runner: &task_runner_description,
                    render_task_runner: null(),
                    thread_priority_setter: None,
                    ui_task_runner: null(),
                };

                let project_args = FlutterProjectArgs {
                    struct_size: size_of::<FlutterProjectArgs>(),
                    assets_path: assets_path.as_ptr(),
                    main_path__unused__: null(),
                    packages_path__unused__: null(),
                    icu_data_path: icu_data_path.as_ptr(),
                    command_line_argc: command_line_argv.len() as c_int,
                    command_line_argv: command_line_argv.as_ptr(),
                    platform_message_callback: Some(platform_message_callback::<BackendData>),
                    vm_snapshot_data: null(),
                    vm_snapshot_data_size: 0,
                    vm_snapshot_instructions: null(),
                    vm_snapshot_instructions_size: 0,
                    isolate_snapshot_data: null(),
                    isolate_snapshot_data_size: 0,
                    isolate_snapshot_instructions: null(),
                    isolate_snapshot_instructions_size: 0,
                    root_isolate_create_callback: None,
                    update_semantics_node_callback: None,
                    update_semantics_custom_action_callback: None,
                    persistent_cache_path: null(),
                    is_persistent_cache_read_only: false,
                    vsync_callback: Some(vsync_callback::<BackendData>),
                    custom_dart_entrypoint: null(),
                    custom_task_runners: &task_runners,
                    shutdown_dart_vm_when_done: true,
                    compositor: &FlutterCompositor::new::<BackendData>(
                        &server_state.loop_handle,
                        this.deref_mut() as *const _ as *mut _,
                    ),
                    dart_old_gen_heap_size: 0,
                    aot_data,
                    compute_platform_resolved_locale_callback: None,
                    dart_entrypoint_argc: 0,
                    dart_entrypoint_argv: null(),
                    log_message_callback: Some(log_callback),
                    log_tag: null(),
                    enable_wide_gamut: false,
                    on_pre_engine_restart_callback: None,
                    update_semantics_callback: None,
                    update_semantics_callback2: None,
                    channel_update_callback: None,
                    view_focus_change_request_callback: Some(
                        view_focus_change_request_callback::<BackendData>,
                    ),
                    engine_id: 0,
                };

                let renderer_config = FlutterRendererConfig {
                    type_: FlutterRendererType_kOpenGL,
                    __bindgen_anon_1: FlutterRendererConfig__bindgen_ty_1 {
                        open_gl: FlutterOpenGLRendererConfig {
                            struct_size: size_of::<FlutterOpenGLRendererConfig>(),
                            make_current: Some(make_current::<BackendData>),
                            clear_current: Some(clear_current::<BackendData>),
                            make_resource_current: Some(make_resource_current::<BackendData>),
                            surface_transformation: Some(surface_transformation::<BackendData>),
                            gl_proc_resolver: Some(gl_proc_resolver),
                            gl_external_texture_frame_callback: Some(
                                gl_external_texture_frame_callback::<BackendData>,
                            ),
                            populate_existing_damage: Some(populate_existing_damage::<BackendData>),

                            // those callback are not used since we are using compositor API but we need to provide them since the multi-view api is not finished
                            present: None,
                            fbo_callback: Some(fbo_callback::<BackendData>),
                            present_with_info: Some(present_with_info::<BackendData>),
                            fbo_reset_after_present: true,
                            fbo_with_frame_info_callback: None,
                        },
                    },
                };

                let mut flutter_engine: FlutterEngineHandle = null_mut();
                let result = unsafe {
                    FlutterEngineInitialize(
                        FLUTTER_ENGINE_VERSION as usize,
                        &renderer_config,
                        &project_args,
                        this.deref_mut() as *const _ as *mut _,
                        &mut flutter_engine,
                    )
                };
                if result != 0 {
                    return Err(
                        format!("Could not initalize the Flutter engine, error {result}").into(),
                    );
                }

                let binary_messenger =
                    Rc::new(RefCell::new(BinaryMessengerImpl::new(flutter_engine)));

                let method_codec = Rc::new(JsonMethodCodec::new());
                let mut platform_method_channel = MethodChannel::<serde_json::Value>::new(
                    binary_messenger.clone(),
                    "platform".to_string(),
                    method_codec.clone(),
                );

                let (tx_platform_message, rx_platform_message) = channel::channel::<(
                    MethodCall<serde_json::Value>,
                    Box<dyn MethodResult<serde_json::Value>>,
                )>();
                platform_method_channel.set_method_call_mpsc_channel(Some(tx_platform_message));

                server_state
                    .loop_handle
                    .insert_source(rx_platform_message, platform_channel_method_handler)
                    .unwrap();

                let mut text_input_channel = MethodChannel::<serde_json::Value>::new(
                    binary_messenger.clone(),
                    "flutter/textinput".to_string(),
                    method_codec.clone(),
                );

                let (tx_text_input_message, rx_text_input_message) = channel::channel::<(
                    MethodCall<serde_json::Value>,
                    Box<dyn MethodResult<serde_json::Value>>,
                )>();

                text_input_channel.set_method_call_mpsc_channel(Some(tx_text_input_message));

                let codec = Rc::new(StandardMethodCodec::new());
                server_state
                    .loop_handle
                    .insert_source(
                        rx_text_input_message,
                        text_input_channel_method_call_handler,
                    )
                    .unwrap();

                // The framework's own platform channel: the clipboard
                // behind copy and paste in the shell's text fields.
                let mut system_platform_channel = MethodChannel::<serde_json::Value>::new(
                    binary_messenger.clone(),
                    "flutter/platform".to_string(),
                    method_codec.clone(),
                );
                let (tx_system_platform_message, rx_system_platform_message) = channel::channel::<(
                    MethodCall<serde_json::Value>,
                    Box<dyn MethodResult<serde_json::Value>>,
                )>();
                system_platform_channel
                    .set_method_call_mpsc_channel(Some(tx_system_platform_message));
                server_state
                    .loop_handle
                    .insert_source(
                        rx_system_platform_message,
                        system_platform_channel_method_handler,
                    )
                    .unwrap();

                let mut mouse_cursor_channel = MethodChannel::<EncodableValue>::new(
                    binary_messenger.clone(),
                    "flutter/mousecursor".to_string(),
                    codec,
                );

                let (tx_mouse_cursor_message, rx_mouse_cursor_message) = channel::channel::<(
                    MethodCall<EncodableValue>,
                    Box<dyn MethodResult<EncodableValue>>,
                )>();

                mouse_cursor_channel.set_method_call_mpsc_channel(Some(tx_mouse_cursor_message));

                server_state
                    .loop_handle
                    .insert_source(
                        rx_mouse_cursor_message,
                        mouse_cursor_channel_method_call_handler,
                    )
                    .unwrap();

                server_state
                    .loop_handle
                    .insert_source(rx_flutter_handled_key_event, |event, _, data| {
                        if let Msg((veshell_event, handled, repeat)) = event {
                            post_flutter_handle_key_event::<BackendData>(
                                data,
                                veshell_event,
                                handled,
                                repeat,
                            );
                        }
                    })
                    .unwrap();

                let task_runner_timer_dispatcher = Dispatcher::new(
                    Timer::immediate(),
                    move |_, _, data: &mut State<BackendData>| {
                        let duration = data.flutter_engine_mut().task_runner.execute_expired_tasks(
                            move |task| {
                                unsafe { FlutterEngineRunTask(flutter_engine, task as *const _) };
                            },
                        );
                        TimeoutAction::ToDuration(duration)
                    },
                );
                let task_runner_timer_registration_token = server_state
                    .loop_handle
                    .register_dispatcher(task_runner_timer_dispatcher.clone())
                    .unwrap();

                server_state
                    .loop_handle
                    .insert_source(
                        rx_reschedule_task_runner_timer,
                        move |event, _, data: &mut State<BackendData>| {
                            if let Msg(duration) = event {
                                task_runner_timer_dispatcher
                                    .as_source_mut()
                                    .set_duration(duration);
                                data.loop_handle
                                    .update(&task_runner_timer_registration_token)
                                    .unwrap();
                            }
                        },
                    )
                    .unwrap();

                let rx_request_external_texture_name_registration_token = server_state
                    .loop_handle
                    .insert_source(rx_request_external_texture_name, move |event, _, data| {
                        if let Msg(texture_id) = event {
                            let texture_swap_chain = data.texture_swapchains.get_mut(&texture_id);
                            let external_texture = match texture_swap_chain {
                                Some(texture) => {
                                    let texture = texture.start_read();
                                    let size = texture.size();
                                    ExternalTexture {
                                        name: texture.tex_id(),
                                        width: size.w.max(0) as usize,
                                        height: size.h.max(0) as usize,
                                    }
                                }
                                None => ExternalTexture::default(),
                            };
                            let _ = tx_external_texture_name.send(external_texture);
                        }
                    })
                    .unwrap();

                let renderer_data = RendererData::new(
                    renderer.egl_context(),
                    flutter_engine_channels,
                    renderer_choice,
                )?;
                let view_target_releaser =
                    renderer_data.framebuffer_importer.view_target_releaser();
                this.write(Self {
                    loop_handle: server_state.loop_handle.clone(),
                    handle: flutter_engine,
                    renderer_data,
                    task_runner: TaskRunner::new(tx_reschedule_task_runner_timer),
                    current_thread_id: std::thread::current().id(),
                    mouse_button_tracker: MouseButtonTracker::new(),
                    binary_messenger: binary_messenger.clone(),
                    platform_method_channel,
                    text_input: TextInput::new(text_input_channel),
                    rx_request_external_texture_name_registration_token,
                    trackpad_scrolling_manager: TrackpadScrollingManager::new(),
                    views_management: ViewsManagement::new(),
                    focused_view_id: None,
                    view_target_releaser,
                });

                // TODO: Delete this function once Box::assume_init gets stabilized.
                pub unsafe fn assume_init<T>(var: Box<MaybeUninit<T>>) -> Box<T> {
                    let raw = Box::into_raw(var);
                    unsafe { Box::from_raw(raw as *mut T) }
                }
                let this = unsafe { assume_init(this) };

                let result = unsafe { FlutterEngineRunInitialized(flutter_engine) };
                if result != 0 {
                    return Err(format!("Could not run the Flutter engine, error {result}").into());
                }
                locales::update_engine_locales(flutter_engine)?;

                Ok((this, embedder_channels))
            })
            .unwrap()
    }

    pub fn current_time_ns() -> u64 {
        unsafe { FlutterEngineGetCurrentTime() }
    }

    pub fn current_time_us() -> u64 {
        unsafe { FlutterEngineGetCurrentTime() / 1000 }
    }

    /// mhz == millihertz
    /// Answers a vsync request for the vblank at `vblank`, the next one being
    /// `interval` later, both on the engine's clock (`CLOCK_MONOTONIC`).
    ///
    /// The engine computes the frame's animations for `vblank`: it must be the
    /// panel's, not the moment the request is answered, or motion is computed
    /// for an instant other than the one it is shown at.
    pub fn on_vsync_at(
        &self,
        baton: Baton,
        vblank: Duration,
        interval: Duration,
    ) -> Result<(), Box<dyn std::error::Error>> {
        let start = u64::try_from(vblank.as_nanos()).unwrap_or(u64::MAX);
        let target = start.saturating_add(u64::try_from(interval.as_nanos()).unwrap_or(0));
        let result = unsafe { FlutterEngineOnVsync(self.handle, baton.0, start, target) };
        if result != 0 {
            return Err(format!("Could not send vsync baton, error {result}").into());
        }
        Ok(())
    }

    pub fn on_vsync(&self, baton: Baton, mhz: u32) -> Result<(), Box<dyn std::error::Error>> {
        let now = unsafe { FlutterEngineGetCurrentTime() };
        let next_frame = now + ((1_000_000.0 / mhz as f64) * 1_000_000.0) as u64;
        let result = unsafe { FlutterEngineOnVsync(self.handle, baton.0, now, next_frame) };
        if result != 0 {
            return Err(format!("Could not send vsync baton, error {result}").into());
        }
        Ok(())
    }

    pub fn send_pointer_event(
        &self,
        event: FlutterPointerEvent,
    ) -> Result<(), Box<dyn std::error::Error>> {
        let result = unsafe { FlutterEngineSendPointerEvent(self.handle, &event as *const _, 1) };
        if result != 0 {
            return Err(format!("Could not send pointer event, error {result}").into());
        }
        Ok(())
    }

    /// Sets the output view that owns platform focus, notifying the engine when
    /// it changes.
    ///
    /// The unfocused view is notified before the newly focused one so that a
    /// common consumer (e.g. a keyboard-parked root scope) is released first.
    /// Passing `None` clears platform focus without focusing another view.
    /// The output view that owns platform focus, as last reported to the
    /// engine.
    pub fn focused_view_id(&self) -> Option<i64> {
        self.focused_view_id
    }

    /// Asks the engine for a new frame of every view, as when content changes:
    /// for a change of how frames are rendered rather than of what they show.
    pub fn schedule_frame(&self) {
        unsafe { embedder::FlutterEngineScheduleFrame(self.handle) };
    }

    pub fn set_focused_view(&mut self, view_id: Option<i64>) {
        if self.focused_view_id == view_id {
            return;
        }
        let previous = self.focused_view_id;
        self.focused_view_id = view_id;
        if let Some(previous) = previous {
            self.send_view_focus_event(previous, FlutterViewFocusState_kUnfocused);
        }
        if let Some(view_id) = view_id {
            self.send_view_focus_event(view_id, FlutterViewFocusState_kFocused);
        }
    }

    fn send_view_focus_event(&self, view_id: i64, state: FlutterViewFocusState) {
        let event = FlutterViewFocusEvent {
            struct_size: size_of::<FlutterViewFocusEvent>(),
            view_id,
            state,
            direction: FlutterViewFocusDirection_kUndefined,
        };
        let result = unsafe { FlutterEngineSendViewFocusEvent(self.handle, &event as *const _) };
        if result != 0 {
            tracing::warn!(
                target: "veshell::geometry",
                view_id,
                state,
                error = result,
                "Could not send view focus event"
            );
        }
    }

    pub fn send_key_event(
        &self,
        event: VeshellKeyEvent,
        repeat: bool,
        notify: bool,
    ) -> Result<(), Box<dyn std::error::Error>> {
        let timestamp = unsafe { FlutterEngineGetCurrentTime() / 1000 };
        let event_type = if repeat {
            FlutterKeyEventType_kFlutterKeyEventTypeRepeat
        } else {
            match event.state {
                KeyState::Pressed => FlutterKeyEventType_kFlutterKeyEventTypeDown,
                KeyState::Released => FlutterKeyEventType_kFlutterKeyEventTypeUp,
            }
        };

        let physical_key = flutter_physical_key(event.key_code);
        let logical_key = flutter_logical_key(event.raw_keysym);
        let raw_keysym = event.raw_keysym.map_or(0, |keysym| keysym.raw());

        // A NUL character cannot cross the C API; such a key is sent without one.
        let character = (event.state != KeyState::Released)
            .then(|| event.keysym.key_char())
            .flatten()
            .and_then(|character| CString::new(character.to_string()).ok());
        let unicode_scalar_values = if event.state == KeyState::Released {
            0
        } else {
            event
                .keysym
                .key_char()
                .map(|character| character as u32)
                .unwrap_or_default()
        };
        let modifiers = (event.mods.shift as u32)
            | ((event.mods.caps_lock as u32) << 1)
            | ((event.mods.ctrl as u32) << 2)
            | ((event.mods.alt as u32) << 3)
            | ((event.mods.num_lock as u32) << 4)
            | ((event.mods.logo as u32) << 26);
        let raw_key_event = json!({
            "keymap": "linux",
            "toolkit": "gtk",
            "keyCode": raw_keysym,
            "scanCode": event.key_code.raw(),
            "modifiers": modifiers,
            "unicodeScalarValues": unicode_scalar_values,
            "specifiedLogicalKey": logical_key,
            "type": match event.state {
                KeyState::Pressed => "keydown",
                KeyState::Released => "keyup",
            },
        });

        let flutter_key_event = FlutterKeyEvent {
            struct_size: std::mem::size_of::<FlutterKeyEvent>(),
            timestamp: timestamp as f64,
            type_: event_type,
            physical: physical_key,
            logical: logical_key,
            character: character.as_ref().map_or(null(), |value| value.as_ptr()),
            synthesized: event.synthesized,
            device_type: 1,
        };

        // The framework queues each KeyData and dispatches the queue when the
        // next legacy `flutter/keyevent` message arrives, so every KeyData
        // must be followed by its own companion before the next key's KeyData.
        // Both are posted to the UI task runner in send order, so the
        // companion goes out right away, as the GTK embedder does. Waiting for
        // the KeyData callback instead let a fast chord queue up behind it:
        // Ctrl down, A down, A up and Ctrl up were then dispatched together,
        // after the keyboard state already showed Ctrl released, and the A
        // reached the shortcuts as a plain A.
        let result = unsafe {
            FlutterEngineSendKeyEvent(
                self.handle,
                &flutter_key_event as *const _,
                None,
                null_mut(),
            )
        };
        if result != 0 {
            return Err(format!("Could not send key event, error {result}").into());
        }

        // The companion's reply is the dispatch result: whether a shortcut or
        // a focused widget handled the key.
        let tx = self
            .renderer_data
            .channels
            .tx_flutter_handled_key_event
            .clone();
        BasicMessageChannel::new(
            self.binary_messenger.clone(),
            "flutter/keyevent".to_string(),
            Rc::new(JsonMessageCodec::new()),
        )
        .send(
            &raw_key_event,
            Some(Box::new(move |response: Option<&[u8]>| {
                if !notify {
                    return;
                }
                let handled = response
                    .and_then(|response| JsonMessageCodec::new().decode_message(response))
                    .and_then(|message| message["handled"].as_bool())
                    .unwrap_or(false);
                tracing::debug!(
                    key_code = event.key_code.raw(),
                    keysym = ?event.keysym,
                    ?handled,
                    "Flutter key event result",
                );
                tx.send((event, handled, repeat)).ok();
            })),
        );
        Ok(())
    }

    pub fn register_external_texture(
        &self,
        texture_id: i64,
    ) -> Result<(), Box<dyn std::error::Error>> {
        let result = unsafe { FlutterEngineRegisterExternalTexture(self.handle, texture_id) };
        if result != 0 {
            return Err(format!("Could not register external texture, error {result}").into());
        }
        Ok(())
    }

    /// Releases an external texture registration. After this call the engine
    /// stops requesting frames for `texture_id`, so the shell can drop the
    /// texture's swapchain and GPU resources.
    pub fn unregister_external_texture(
        &self,
        texture_id: i64,
    ) -> Result<(), Box<dyn std::error::Error>> {
        let result = unsafe { FlutterEngineUnregisterExternalTexture(self.handle, texture_id) };
        if result != 0 {
            return Err(format!("Could not unregister external texture, error {result}").into());
        }
        Ok(())
    }

    pub fn mark_external_texture_frame_available(
        &self,
        texture_id: i64,
    ) -> Result<(), Box<dyn std::error::Error>> {
        let result =
            unsafe { FlutterEngineMarkExternalTextureFrameAvailable(self.handle, texture_id) };
        if result != 0 {
            return Err(
                format!("Could not mark external texture frame available, error {result}").into(),
            );
        }
        Ok(())
    }

    /// Marks a new frame of `texture_id`, `size` pixels large, of which only
    /// `damage` (in pixels of the frame) differs from the previous frame: the
    /// engine then only repaints that part of the texture.
    pub fn mark_external_texture_frame_available_with_damage(
        &self,
        texture_id: i64,
        size: Size<i32, BufferCoords>,
        damage: &[Rectangle<i32, BufferCoords>],
    ) -> Result<(), Box<dyn std::error::Error>> {
        let mut rects: Vec<embedder::FlutterRect> = damage
            .iter()
            .map(|rect| embedder::FlutterRect {
                left: rect.loc.x as f64,
                top: rect.loc.y as f64,
                right: (rect.loc.x + rect.size.w) as f64,
                bottom: (rect.loc.y + rect.size.h) as f64,
            })
            .collect();
        let frame_info = embedder::FlutterExternalTextureFrameInfo {
            struct_size: size_of::<embedder::FlutterExternalTextureFrameInfo>(),
            size: embedder::FlutterUIntSize {
                width: size.w.max(0) as u32,
                height: size.h.max(0) as u32,
            },
            damage: embedder::FlutterDamage {
                struct_size: size_of::<embedder::FlutterDamage>(),
                num_rects: rects.len(),
                damage: rects.as_mut_ptr(),
            },
        };
        let result = unsafe {
            embedder::FlutterEngineMarkExternalTextureFrameAvailableWithInfo(
                self.handle,
                texture_id,
                &frame_info,
            )
        };
        if result != 0 {
            return Err(
                format!("Could not mark external texture frame available, error {result}").into(),
            );
        }
        Ok(())
    }

    pub fn monitor_layout_changed(&mut self, outputs: Vec<Output>, revision: u64) {
        self.platform_method_channel.invoke_method(
            "monitor_layout_changed",
            Some(Box::new(json!(MonitorsMessage {
                revision,
                monitors: outputs.into_iter().map(MyOutput).collect()
            }))),
            None,
        );
    }

    pub fn set_environment_variable(&mut self, key: &str, value: Option<&str>) {
        self.set_environment_variables(HashMap::from([(key, value)]));
    }

    pub fn set_environment_variables(
        &mut self,
        environment_variables: HashMap<&str, Option<&str>>,
    ) {
        self.platform_method_channel.invoke_method(
            "set_environment_variables",
            Some(Box::new(json!(EnvironmentVariables {
                environment_variables,
            }))),
            None,
        );
    }

    pub fn update_display(&mut self, display_id: u64) {
        let _result = unsafe {
            FlutterEngineNotifyDisplayUpdate(
                self.handle,
                FlutterEngineDisplaysUpdateType_kFlutterEngineDisplaysUpdateTypeStartup,
                &FlutterEngineDisplay {
                    struct_size: size_of::<FlutterEngineDisplay>(),
                    display_id,
                    single_display: true,
                    refresh_rate: 60.,
                    width: 200,
                    height: 200,
                    device_pixel_ratio: 1.,
                },
                1,
            )
        };
    }
}

impl<BackendData: Backend + 'static> Drop for FlutterEngine<BackendData> {
    fn drop(&mut self) {
        if !self.handle.is_null() {
            // Avoid indefinite hang in the Flutter render thread waiting for an external texture.
            let token = self.rx_request_external_texture_name_registration_token;
            self.loop_handle.remove(token);
            let _ = unsafe { FlutterEngineShutdown(self.handle) };
        }
    }
}

struct RendererData {
    gl: Gles2,
    main_egl_context: EGLContext,
    resource_egl_context: EGLContext,
    channels: FlutterEngineChannels,
    framebuffer_importer: GlesFramebufferImporter,
}

// Ironically, EGLContext which contains EGLDisplay is Send, but EGLDisplay is not.
// This impl is not needed, but it's here to make it explicit that it's safe to send this struct
// to the Flutter render thread.
unsafe impl Send for RendererData {}

impl RendererData {
    fn new(
        root_egl_context: &EGLContext,
        channels: FlutterEngineChannels,
        renderer: Renderer,
    ) -> Result<Self, Box<dyn std::error::Error>> {
        unsafe { root_egl_context.make_current()? };

        let egl_display = root_egl_context.display();
        let pixel_format_requirements = PixelFormatRequirements::_8_bit();
        // GLES 3 gives Impeller multisampled offscreen passes and Veshell its
        // multisampled render targets (see GlesFramebufferImporter); GLES 2
        // still renders, aliased.
        let context_of_version = |version| {
            EGLContext::new_shared_with_config(
                egl_display,
                root_egl_context,
                GlAttributes {
                    version,
                    profile: Some(GlProfile::Core),
                    debug: false,
                    vsync: false,
                },
                pixel_format_requirements,
            )
        };
        let new_context = || context_of_version((3, 0)).or_else(|_| context_of_version((2, 0)));

        Ok(Self {
            gl: Gles2::load_with(|s| unsafe { egl::get_proc_address(s) } as *const _),
            main_egl_context: new_context()?,
            resource_egl_context: new_context()?,
            channels,
            framebuffer_importer: unsafe {
                GlesFramebufferImporter::new(egl_display.clone(), renderer.multisamples())?
            },
        })
    }
}

pub struct FlutterEngineChannels {
    tx_baton: channel::Sender<Baton>,
    tx_request_external_texture_name: channel::Sender<i64>,
    rx_external_texture_name: channel::Channel<ExternalTexture>,
    tx_flutter_handled_key_event: channel::Sender<(VeshellKeyEvent, bool, bool)>,
}

/// The GL texture currently holding a client surface, as handed to the engine.
///
/// The size has to be the texture's own: Skia falls back to the size it asks
/// for when the embedder leaves it at zero, but Impeller wraps the texture
/// with exactly the size given and rejects an empty one.
#[derive(Clone, Copy, Debug, Default)]
pub struct ExternalTexture {
    /// The GL texture name; 0 when the surface has no texture.
    pub name: u32,
    pub width: usize,
    pub height: usize,
}

pub struct EmbedderChannels {
    pub rx_baton: channel::Channel<Baton>,
}

use std::fs::{self, File};
use std::io::Write;

/// We both save a vmService.json file and set and Env variable to be either be able to connect inside running shell or in child shell
fn propagate_vm_service(host: &str, port: i32) -> Result<(), Box<dyn std::error::Error>> {
    std::env::set_var(
        "VESHELL_VM_SERVICE_URL",
        format!(r#"http://{host}:{port}/"#),
    );
    if std::env::var("VESHELL_VSCODE_DEBUG").is_ok() {
        let vm_service = json!({
            "uri": format!(r#"http://{host}:{port}/"#),
        });

        let path = ".vscode/vmService.json";
        if let Some(parent) = Path::new(path).parent() {
            fs::create_dir_all(parent)?;
        }
        let mut file = File::create(path)?;
        file.write_all(vm_service.to_string().as_bytes())?;
    }

    Ok(())
}

unsafe extern "C" fn log_callback(_: *const i8, message: *const i8, _: *mut c_void) {
    //let tag = std::ffi::CStr::from_ptr(tag).to_string_lossy().into_owned();
    let message = std::ffi::CStr::from_ptr(message)
        .to_string_lossy()
        .into_owned();
    tracing::debug!("tracing flutter {}", message);
}
