use std::ffi::c_void;

use crate::capture::private_mask::{self, FrameMask};
use crate::{
    backend::Backend,
    flutter_engine::{
        embedder::{
            FlutterBackingStore, FlutterBackingStoreConfig,
            FlutterBackingStoreType_kFlutterBackingStoreTypeOpenGL,
            FlutterBackingStore__bindgen_ty_1, FlutterCompositor, FlutterDamage,
            FlutterLayerContentType_kFlutterLayerContentTypeBackingStore,
            FlutterOpenGLBackingStore, FlutterOpenGLBackingStore__bindgen_ty_1,
            FlutterOpenGLFramebuffer, FlutterOpenGLTargetType_kFlutterOpenGLTargetTypeFramebuffer,
            FlutterPresentViewInfo, FlutterViewId,
        },
        view::{AcquiredBackingStore, BackingStoreId, FlutterFrameFence, Frame},
        FlutterEngine,
    },
    gles_framebuffer_importer::{PaintedRegion, Present},
    state::State,
};
use smithay::backend::egl::fence::EGLFence;
use smithay::backend::renderer::sync::SyncPoint;
use smithay::reexports::calloop::channel::Event::Msg;
use smithay::reexports::calloop::{channel, LoopHandle};
use smithay::utils::{Buffer, Rectangle};
struct BackingStoreRequest {
    config: FlutterBackingStoreConfig,
    reply: channel::Sender<Option<AcquiredBackingStore>>,
}

enum BackingStoreEvent {
    /// A frame Flutter submitted, the point its rendering completes, and
    /// what differs from the view's previous frame (`None`: all of it), and
    /// where it shows private tiles.
    Presented(
        BackingStoreId,
        SyncPoint,
        Option<Rectangle<i32, Buffer>>,
        FrameMask,
    ),
    Collected(BackingStoreId),
}

/// Flutter-side user data for one backing store. `texture_fbo` is set for the
/// texture-backed fallback so the collect callback can release the framebuffer
/// object attached to it. `present` moves the view's frame into the backing
/// store when it is presented.
struct BackingStoreMeta {
    id: BackingStoreId,
    texture_fbo: Option<u32>,
    present: Option<Present>,
}

pub struct CompositorUserData {
    tx_request_buffer: channel::Sender<BackingStoreRequest>,
    tx_backing_store_event: channel::Sender<BackingStoreEvent>,
    flutter_engine_ptr: *mut c_void,
}

impl FlutterCompositor {
    pub fn new<BackendData>(
        loop_handle: &LoopHandle<'static, State<BackendData>>,
        flutter_engine_ptr: *mut c_void,
    ) -> Self
    where
        BackendData: Backend + 'static,
    {
        let (tx_request_buffer, rx_on_buffer_requested) = channel::channel::<BackingStoreRequest>();
        let (tx_backing_store_event, rx_on_backing_store_event) =
            channel::channel::<BackingStoreEvent>();

        loop_handle
            .insert_source(rx_on_buffer_requested, move |request, _, data| {
                if let Msg(request) = request {
                    // Split the borrows: the texture-backed fallback needs the
                    // primary renderer to allocate a backing texture.
                    let State {
                        backend_data,
                        flutter_engine,
                        ..
                    } = data;
                    let flutter_engine = flutter_engine.as_mut().unwrap();
                    let backing_store = flutter_engine
                        .views_management
                        .views
                        .get_mut(&request.config.view_id)
                        .and_then(|view| {
                            view.acquire_backing_store(|width, height| {
                                backend_data.new_texture(width, height)
                            })
                        });

                    if let Err(error) = request.reply.send(backing_store) {
                        if let Some(backing_store) = error.0 {
                            if let Some(view) = flutter_engine
                                .views_management
                                .views
                                .get_mut(&backing_store.id.view_id)
                            {
                                view.discard_backing_store(backing_store.id);
                            }
                        }
                    }
                }
            })
            .unwrap();

        loop_handle
            .insert_source(rx_on_backing_store_event, move |event, _, data| {
                if let Msg(event) = event {
                    // Snapshot the freeze flag first: the mutable engine
                    // borrow must not overlap it.
                    let freeze = data.capture_state.session.is_some();
                    let flutter_engine = data.flutter_engine_mut();
                    match event {
                        BackingStoreEvent::Presented(id, sync, damage, mask) => {
                            // While a screenshot session freezes the
                            // desktop, late Flutter frames must not
                            // replace the frame captured at hotkey time.
                            if freeze {
                                if let Some(view) =
                                    flutter_engine.views_management.views.get_mut(&id.view_id)
                                {
                                    view.hold_backing_store(id, damage);
                                }
                            } else if let Some(view) =
                                flutter_engine.views_management.views.get_mut(&id.view_id)
                            {
                                view.present_backing_store(id, sync, damage, mask);
                            }
                            // The presented frame is fresh output damage:
                            // every screen-cast session on this output
                            // delivers a throttled frame copy now.
                            crate::portal::service::on_view_frame_presented(data, id.view_id);
                            // A local recording on this output also
                            // rides the damage signal instead of
                            // rendering an unconditional 30 Hz loop.
                            crate::capture::on_view_frame_presented_for_recording(data, id.view_id);
                            // The presented frame is fresh damage: composite
                            // it (rendering is on demand).
                            data.request_render();
                        }
                        BackingStoreEvent::Collected(id) => {
                            if let Some(view) =
                                flutter_engine.views_management.views.get_mut(&id.view_id)
                            {
                                view.discard_backing_store(id);
                            }
                        }
                    }
                }
            })
            .unwrap();

        let user_data = Box::into_raw(Box::new(CompositorUserData {
            tx_request_buffer,
            tx_backing_store_event,
            flutter_engine_ptr,
        })) as *mut c_void;

        FlutterCompositor {
            struct_size: size_of::<FlutterCompositor>(),
            user_data,
            create_backing_store_callback: Some(create_backing_store_callback::<BackendData>),
            collect_backing_store_callback: Some(collect_backing_store_callback::<BackendData>),
            present_layers_callback: None,
            // Flutter must request another framebuffer every frame
            // because we're using a triple-buffered swapchain.
            avoid_backing_store_cache: true,
            present_view_callback: Some(present_view_callback::<BackendData>),
            populate_view_existing_damage_callback: Some(
                populate_view_existing_damage_callback::<BackendData>,
            ),
        }
    }
}

pub unsafe extern "C" fn create_backing_store_callback<BackendData>(
    config: *const FlutterBackingStoreConfig,
    backing_store_out: *mut FlutterBackingStore,
    user_data: *mut c_void,
) -> bool
where
    BackendData: Backend + 'static,
{
    if config.is_null() || backing_store_out.is_null() || user_data.is_null() {
        return false;
    }
    let compositor_data = &mut *(user_data as *mut CompositorUserData);
    let flutter_engine =
        &mut *(compositor_data.flutter_engine_ptr as *mut FlutterEngine<BackendData>);
    let (reply, response) = channel::channel::<Option<AcquiredBackingStore>>();
    if compositor_data
        .tx_request_buffer
        .send(BackingStoreRequest {
            config: *config,
            reply,
        })
        .is_err()
    {
        return false;
    }

    if let Ok(Some(backing_store)) = response.recv() {
        let context = &flutter_engine.renderer_data.main_egl_context;
        let importer = &mut flutter_engine.renderer_data.framebuffer_importer;
        let view_id = backing_store.id.view_id;
        let (target, texture_fbo) = match &backing_store.frame {
            Frame::Dmabuf(dmabuf) => (
                importer
                    .import_framebuffer(context, view_id, dmabuf.clone())
                    .ok(),
                None,
            ),
            Frame::Texture(texture) => match importer.import_texture(context, view_id, texture) {
                Ok((fbo, target)) => (Some(target), Some(fbo)),
                Err(_) => (None, None),
            },
        };
        let (name, present) =
            target.map_or((0, None), |target| (target.render_fbo, target.present));
        if name == 0 {
            if let Some(texture_fbo) = texture_fbo {
                let _ = importer.release_texture_framebuffer(context, texture_fbo);
            }
            let _ = compositor_data
                .tx_backing_store_event
                .send(BackingStoreEvent::Collected(backing_store.id));
            return false;
        }

        *backing_store_out = FlutterBackingStore {
            struct_size: std::mem::size_of::<FlutterBackingStore>(),
            user_data: Box::into_raw(Box::new(BackingStoreMeta {
                id: backing_store.id,
                texture_fbo,
                present,
            })) as *mut c_void,
            type_: FlutterBackingStoreType_kFlutterBackingStoreTypeOpenGL,
            did_update: true,
            __bindgen_anon_1: FlutterBackingStore__bindgen_ty_1 {
                open_gl: FlutterOpenGLBackingStore {
                    type_: FlutterOpenGLTargetType_kFlutterOpenGLTargetTypeFramebuffer,
                    __bindgen_anon_1: FlutterOpenGLBackingStore__bindgen_ty_1 {
                        framebuffer: FlutterOpenGLFramebuffer {
                            // RGBA8
                            target: 0x8058,
                            name,
                            user_data: std::ptr::null_mut(),
                            destruction_callback: Some(framebuffer_destruction_callback),
                        },
                    },
                },
            },
        }
    } else {
        return false;
    }
    true
}

/// Called when the engine drops its wrapper of a backing store's framebuffer.
///
/// The framebuffer itself is released in [collect_backing_store_callback].
/// The callback still has to exist: the Impeller render target calls it
/// without checking for null, where Skia's path checks.
unsafe extern "C" fn framebuffer_destruction_callback(_user_data: *mut c_void) {}

pub unsafe extern "C" fn collect_backing_store_callback<BackendData>(
    renderer: *const FlutterBackingStore,
    user_data: *mut c_void,
) -> bool
where
    BackendData: Backend + 'static,
{
    if user_data.is_null() {
        return false;
    }
    let compositor_data = &mut *(user_data as *mut CompositorUserData);
    if renderer.is_null() {
        return false;
    }
    let backing_store_meta = (*renderer).user_data as *mut BackingStoreMeta;
    if backing_store_meta.is_null() {
        return false;
    }
    let backing_store_meta = Box::from_raw(backing_store_meta);
    if let Some(texture_fbo) = backing_store_meta.texture_fbo {
        let flutter_engine =
            &mut *(compositor_data.flutter_engine_ptr as *mut FlutterEngine<BackendData>);
        let _ = flutter_engine
            .renderer_data
            .framebuffer_importer
            .release_texture_framebuffer(
                &flutter_engine.renderer_data.main_egl_context,
                texture_fbo,
            );
    }
    let _ = compositor_data
        .tx_backing_store_event
        .send(BackingStoreEvent::Collected(backing_store_meta.id));

    true
}

pub unsafe extern "C" fn present_view_callback<BackendData>(
    info: *const FlutterPresentViewInfo,
) -> bool
where
    BackendData: Backend + 'static,
{
    if info.is_null() {
        return false;
    }
    let user_data = (*info).user_data;
    if user_data.is_null() || (*info).layers.is_null() || (*info).layers_count == 0 {
        return false;
    }
    let compositor_data = &mut *(user_data as *mut CompositorUserData);
    let flutter_engine =
        &mut *(compositor_data.flutter_engine_ptr as *mut FlutterEngine<BackendData>);
    let mut backing_store_id = None;
    let mut present = None;
    for layer in std::slice::from_raw_parts((*info).layers, (*info).layers_count) {
        if layer.is_null() {
            return false;
        }
        let layer = &**layer;
        if layer.type_ != FlutterLayerContentType_kFlutterLayerContentTypeBackingStore {
            continue;
        }
        let backing_store = layer.__bindgen_anon_1.backing_store;
        if backing_store.is_null() {
            return false;
        }
        let meta = (*backing_store).user_data as *const BackingStoreMeta;
        if meta.is_null() || (*meta).id.view_id != (*info).view_id {
            return false;
        }
        if backing_store_id.replace((*meta).id).is_some() {
            return false;
        }
        present = (*meta).present;
    }

    // The frame is submitted: move it into the backing store before the
    // fence that lets the compositor sample it.
    let damage = present.and_then(|present| {
        flutter_engine
            .renderer_data
            .framebuffer_importer
            .present(present, painted_region(&*info))
    });
    let sync = frame_sync_point(&flutter_engine.renderer_data);
    let mask = private_mask::of_presented_frame((*info).view_id);

    backing_store_id
        .and_then(|id| {
            compositor_data
                .tx_backing_store_event
                .send(BackingStoreEvent::Presented(id, sync, damage, mask))
                .ok()
        })
        .is_some()
}

/// What Flutter painted of the frame, when it painted only part of it.
unsafe fn painted_region(info: &FlutterPresentViewInfo) -> Option<PaintedRegion> {
    let has_field = info.struct_size
        >= std::mem::offset_of!(FlutterPresentViewInfo, painted_region)
            + std::mem::size_of::<*const crate::flutter_engine::embedder::FlutterRect>();
    if !has_field || info.painted_region.is_null() {
        return None;
    }
    let rect = &*info.painted_region;
    Some(PaintedRegion {
        left: rect.left,
        top: rect.top,
        right: rect.right,
        bottom: rect.bottom,
    })
}

/// Tells the engine, before it renders a frame of `view_id`, whether the
/// view's target still holds the view's last frame: if so, only what changed
/// is rendered (see `GlesFramebufferImporter::keeps_last_frame`).
///
/// Called on the raster thread.
pub unsafe extern "C" fn populate_view_existing_damage_callback<BackendData>(
    view_id: FlutterViewId,
    existing_damage: *mut FlutterDamage,
    user_data: *mut c_void,
) -> bool
where
    BackendData: Backend + 'static,
{
    if user_data.is_null() || existing_damage.is_null() {
        return false;
    }
    let compositor_data = &mut *(user_data as *mut CompositorUserData);
    let flutter_engine =
        &mut *(compositor_data.flutter_engine_ptr as *mut FlutterEngine<BackendData>);
    if !flutter_engine
        .renderer_data
        .framebuffer_importer
        .keeps_last_frame(view_id)
    {
        return false;
    }
    // Everything else is in the last frame.
    (*existing_damage).num_rects = 0;
    true
}

/// The point at which the frame Flutter just submitted is fully rendered.
///
/// The compositor samples the frame from another context, so it must not read
/// it before Flutter's commands complete. A fence lets the compositor's GPU
/// wait for them when it composites the frame, instead of blocking the raster
/// thread here until the GPU is done (`glFinish`), a stall that grows with
/// every other client loading the GPU.
///
/// Called on the raster thread, with Flutter's context current.
fn frame_sync_point(renderer_data: &super::RendererData) -> SyncPoint {
    match EGLFence::create(renderer_data.main_egl_context.display()) {
        Ok(fence) => {
            // A native fence only gets its file descriptor, and the
            // compositor's context only sees the commands it follows, once
            // they are flushed.
            unsafe { renderer_data.gl.Flush() };
            SyncPoint::from(FlutterFrameFence::new(
                fence,
                renderer_data.main_egl_context.display().clone(),
            ))
        }
        Err(error) => {
            static WARNED: std::sync::Once = std::sync::Once::new();
            WARNED.call_once(|| {
                tracing::warn!(
                    ?error,
                    "No EGL fence for Flutter frames: waiting for each one to render"
                );
            });
            unsafe { renderer_data.gl.Finish() };
            SyncPoint::signaled()
        }
    }
}
