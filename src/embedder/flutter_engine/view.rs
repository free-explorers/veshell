use std::collections::HashMap;
use std::ffi::c_void;

use crate::flutter_engine::channel::Event::Msg;
use crate::flutter_engine::embedder::{
    FlutterAddViewInfo, FlutterAddViewResult, FlutterEngineAddView, FlutterEngineRemoveView,
    FlutterEngineSendWindowMetricsEvent, FlutterRemoveViewInfo, FlutterRemoveViewResult,
    FlutterWindowMetricsEvent,
};
use crate::{backend::Backend, capture::private_mask::FrameMask, flutter_engine::FlutterEngine};
use smithay::backend::allocator::dmabuf::{AnyError, AsDmabuf, Dmabuf};
use smithay::backend::allocator::{Allocator, Buffer as _, Slot, Swapchain};
use smithay::backend::egl::{fence::EGLFence, ffi, EGLDisplay};
use smithay::backend::renderer::element::Id;
use smithay::backend::renderer::gles::GlesTexture;
use smithay::backend::renderer::sync::{Fence, Interrupted, SyncPoint};
use smithay::backend::renderer::utils::{DamageBag, DamageSnapshot};
use smithay::backend::renderer::Texture;
use smithay::output::Output;
use smithay::reexports::calloop::channel;
use smithay::utils::{Buffer, Physical, Rectangle, SerialCounter, Size};
use std::os::fd::OwnedFd;
use tracing::debug;
pub struct OutputViewIdWrapper {
    pub view_id: i64,
}

/// Returns the Flutter view id assigned to `output`, if any.
///
/// An output can be present in the space slightly before its view id is
/// inserted (connect/disconnect races, or leased/non-desktop connectors that
/// never get a view). Callers that route input must treat `None` as "no view"
/// instead of assuming the wrapper is always there.
pub fn view_id_for_output(output: &Output) -> Option<i64> {
    output
        .user_data()
        .get::<OutputViewIdWrapper>()
        .map(|wrapper| wrapper.view_id)
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub struct BackingStoreId {
    pub view_id: i64,
    pub generation: u64,
}

/// One Flutter frame ready to be composited.
///
/// Hardware backends hand Flutter a GBM dmabuf; backends without a DRM render
/// node (software EGL, e.g. a VM without 3D acceleration) hand it a plain GL
/// texture instead. Both are cheap to clone and keep the frame alive until the
/// compositor has sampled it.
#[derive(Debug, Clone)]
pub enum Frame {
    Dmabuf(Dmabuf),
    Texture(GlesTexture),
}

impl Frame {
    /// Its size, in pixels.
    pub fn size(&self) -> Size<i32, Physical> {
        let size = match self {
            Self::Dmabuf(dmabuf) => dmabuf.size(),
            Self::Texture(texture) => texture.size(),
        };
        (size.w, size.h).into()
    }
}

/// The fence Flutter's raster thread creates after rendering a frame, with the
/// display it belongs to.
#[derive(Debug)]
pub struct FlutterFrameFence {
    fence: EGLFence,
    display: EGLDisplay,
}

impl FlutterFrameFence {
    pub fn new(fence: EGLFence, display: EGLDisplay) -> Self {
        Self { fence, display }
    }

    /// Makes the commands the current context submits next wait on the GPU
    /// for the frame. Returns `false` when the current context is not on the
    /// fence's display (another GPU); nothing is waited for then.
    ///
    /// Unlike the renderer's own wait, this leaves the context's draw surface
    /// bound: that wait makes the context current without one, which breaks a
    /// frame being drawn into a window (the nested backend).
    pub fn wait_in_current_context(&self) -> bool {
        let current = unsafe { ffi::egl::GetCurrentDisplay() };
        current == self.display.get_display_handle().handle
            && self.fence.wait(&self.display).is_ok()
    }
}

impl Fence for FlutterFrameFence {
    fn is_signaled(&self) -> bool {
        Fence::is_signaled(&self.fence)
    }

    fn wait(&self) -> Result<(), Interrupted> {
        Fence::wait(&self.fence)
    }

    fn is_exportable(&self) -> bool {
        Fence::is_exportable(&self.fence)
    }

    fn export(&self) -> Option<OwnedFd> {
        Fence::export(&self.fence)
    }
}

/// The frame a view currently shows, with the identity the damage tracker
/// needs to tell a new Flutter frame from the same one composited again.
///
/// The element id is stable for the view's lifetime and the damage only moves
/// when Flutter presents a frame that differs. A fresh id on every composite would make
/// the whole output look new each time: every render would repaint and flip,
/// on-demand rendering would never go idle, and a game frame would wait behind
/// the shell's own flips.
#[derive(Debug, Clone)]
pub struct PresentedFrame {
    pub frame: Frame,
    /// Reached once Flutter has finished rendering `frame`: whatever samples
    /// it waits for this first.
    pub sync: SyncPoint,
    pub element_id: Id,
    /// What changed in the view's frames, frame after frame: the compositor
    /// repaints only that part of the output.
    pub damage: DamageSnapshot<i32, Buffer>,
    /// Where it shows private tiles, which captures cover.
    pub mask: FrameMask,
}

pub struct AcquiredBackingStore {
    pub id: BackingStoreId,
    pub frame: Frame,
}

/// Buffers a Flutter view renders into.
pub enum ViewSwapchain {
    Dmabuf(Swapchain<Box<dyn Allocator<Buffer = Dmabuf, Error = AnyError> + 'static>>),
    /// Used when the EGL context has no DRM device to allocate dmabufs from.
    Texture(TextureSwapchain),
}

impl ViewSwapchain {
    pub fn texture(width: u32, height: u32) -> Self {
        Self::Texture(TextureSwapchain::new(width, height))
    }

    fn resize(&mut self, width: u32, height: u32) {
        match self {
            Self::Dmabuf(swapchain) => swapchain.resize(width, height),
            Self::Texture(swapchain) => swapchain.resize(width, height),
        }
    }

    fn submitted(&mut self, slot: &Slot<Dmabuf>) {
        if let Self::Dmabuf(swapchain) = self {
            swapchain.submitted(slot);
        }
    }

    fn recycle(&mut self, texture: GlesTexture) {
        if let Self::Texture(swapchain) = self {
            swapchain.recycle(texture);
        }
    }
}

/// A small pool of GL textures for the software/nested fallback path.
///
/// The textures are allocated lazily through [`VeshellView::acquire_backing_store`],
/// which has access to the backend renderer. Idle textures are reused across
/// frames so steady-state rendering does not create a texture per frame.
pub struct TextureSwapchain {
    width: u32,
    height: u32,
    idle: Vec<GlesTexture>,
}

impl TextureSwapchain {
    fn new(width: u32, height: u32) -> Self {
        Self {
            width,
            height,
            idle: Vec::new(),
        }
    }

    fn acquire(
        &mut self,
        create: impl FnOnce(u32, u32) -> Option<GlesTexture>,
    ) -> Option<GlesTexture> {
        while let Some(texture) = self.idle.pop() {
            if texture.size() == Size::from((self.width as i32, self.height as i32)) {
                return Some(texture);
            }
        }
        create(self.width, self.height)
    }

    fn recycle(&mut self, texture: GlesTexture) {
        if texture.size() == Size::from((self.width as i32, self.height as i32)) {
            self.idle.push(texture);
        }
    }

    fn resize(&mut self, width: u32, height: u32) {
        if self.width == width && self.height == height {
            return;
        }
        self.width = width;
        self.height = height;
        self.idle.clear();
    }
}

struct InFlightFrame {
    frame: Frame,
    slot: Option<Slot<Dmabuf>>,
}

pub struct ViewsManagement {
    serials: SerialCounter,
    pub views: HashMap<i64, VeshellView>,
}

impl ViewsManagement {
    pub fn new() -> Self {
        Self {
            serials: SerialCounter::new(),
            views: HashMap::new(),
        }
    }
}

pub struct VeshellView {
    view_id: i64,
    size: (u32, u32),
    pub swapchain: ViewSwapchain,
    next_backing_store_generation: u64,
    in_flight: HashMap<u64, InFlightFrame>,
    pub last_rendered: Option<Frame>,
    /// Holds the presented dmabuf slot so the swapchain cannot recycle the
    /// buffer while it is still being composited. Texture frames do not need
    /// this: the texture itself is kept alive by `last_rendered`.
    last_rendered_slot: Option<Slot<Dmabuf>>,
    /// When Flutter's rendering of `last_rendered` completes.
    last_rendered_sync: SyncPoint,
    /// Where `last_rendered` shows private tiles.
    last_rendered_mask: FrameMask,
    pub last_rendered_generation: Option<u64>,
    /// Render-element identity of this view's frame (see [`PresentedFrame`]).
    element_id: Id,
    /// What each frame that replaced `last_rendered` changed, in the
    /// texture's coordinates.
    damage: DamageBag<i32, Buffer>,
    /// What the frames held back from the screen changed (`None`: anything):
    /// the next frame shown differs from the one on screen by that too.
    unshown_damage: Option<Vec<Rectangle<i32, Buffer>>>,
}

impl VeshellView {
    /// The frame to composite, with its damage-tracking identity.
    pub fn presented_frame(&self) -> Option<PresentedFrame> {
        Some(PresentedFrame {
            frame: self.last_rendered.clone()?,
            sync: self.last_rendered_sync.clone(),
            element_id: self.element_id.clone(),
            damage: self.damage.snapshot(),
            mask: self.last_rendered_mask.clone(),
        })
    }

    pub fn acquire_backing_store(
        &mut self,
        create_texture: impl FnOnce(u32, u32) -> Option<GlesTexture>,
    ) -> Option<AcquiredBackingStore> {
        let (frame, slot) = match &mut self.swapchain {
            ViewSwapchain::Dmabuf(swapchain) => {
                let slot = swapchain.acquire().ok().flatten()?;
                let dmabuf = slot.export().ok()?;
                (Frame::Dmabuf(dmabuf), Some(slot))
            }
            ViewSwapchain::Texture(swapchain) => {
                let texture = swapchain.acquire(create_texture)?;
                (Frame::Texture(texture), None)
            }
        };

        let generation = self.next_backing_store_generation;
        self.next_backing_store_generation = self.next_backing_store_generation.wrapping_add(1);
        self.in_flight.insert(
            generation,
            InFlightFrame {
                frame: frame.clone(),
                slot,
            },
        );

        Some(AcquiredBackingStore {
            id: BackingStoreId {
                view_id: self.view_id,
                generation,
            },
            frame,
        })
    }

    /// Shows a submitted frame; `damage` is what it changed from the frame
    /// before it (`None`: anything), `mask` where it shows private tiles.
    pub fn present_backing_store(
        &mut self,
        id: BackingStoreId,
        sync: SyncPoint,
        damage: Option<Rectangle<i32, Buffer>>,
        mask: FrameMask,
    ) -> bool {
        if id.view_id != self.view_id {
            return false;
        }
        let Some(frame) = self.in_flight.remove(&id.generation) else {
            return false;
        };

        if let Some(slot) = frame.slot {
            self.swapchain.submitted(&slot);
            // Keep the slot alive until the next presented frame, exactly like
            // the old `last_rendered_slot` field: dropping it here would mark
            // the buffer free while the compositor may still be sampling it.
            self.last_rendered_slot = Some(slot);
        }
        self.last_rendered_generation = Some(id.generation);
        self.last_rendered_sync = sync;
        self.last_rendered_mask = mask;
        match self.take_unshown_damage(damage) {
            Some(rects) => self.damage.add(rects),
            None => self.damage.reset(),
        }
        if let Some(previous) = self.last_rendered.replace(frame.frame) {
            self.recycle(previous);
        }
        true
    }

    pub fn discard_backing_store(&mut self, id: BackingStoreId) {
        if id.view_id == self.view_id {
            if let Some(frame) = self.in_flight.remove(&id.generation) {
                self.recycle(frame.frame);
            }
        }
    }

    /// Drops a just-presented backing store without showing it: while a
    /// screenshot session freezes the desktop, nothing may replace the
    /// frame the user is looking at.
    pub fn hold_backing_store(
        &mut self,
        id: BackingStoreId,
        damage: Option<Rectangle<i32, Buffer>>,
    ) {
        if id.view_id == self.view_id {
            if let Some(frame) = self.in_flight.remove(&id.generation) {
                self.unshown_damage = self.take_unshown_damage(damage);
                self.recycle(frame.frame);
            }
        }
    }

    /// The frames held back's damage, with `damage` added.
    fn take_unshown_damage(
        &mut self,
        damage: Option<Rectangle<i32, Buffer>>,
    ) -> Option<Vec<Rectangle<i32, Buffer>>> {
        let mut unshown = self.unshown_damage.replace(Vec::new())?;
        unshown.push(damage?);
        Some(unshown)
    }

    fn recycle(&mut self, frame: Frame) {
        if let Frame::Texture(texture) = frame {
            self.swapchain.recycle(texture);
        }
    }
}

struct AddViewData {
    tx_done: channel::Sender<(i64, bool)>,
    view_id: i64,
}

struct RemoveViewData {
    tx_done: channel::Sender<(i64, bool)>,
    view_id: i64,
}

impl<BackendData: Backend + 'static> FlutterEngine<BackendData> {
    pub fn add_view(&mut self, display_id: u64, output: &Output) -> i64 {
        let (tx_done, rx_done) = channel::channel::<(i64, bool)>();

        let serial: u32 = self.views_management.serials.next_serial().into();
        let view_id: i64 = serial as i64;

        let add_view_data = Box::new(AddViewData { tx_done, view_id });

        let mode = output.current_mode().unwrap();
        // A rotated output lays out its Flutter surface at the transposed
        // (logical) size; the compositor's output transform maps it back onto
        // the physical framebuffer.
        let size = output.current_transform().transform_size(mode.size);
        tracing::info!(
            target: "veshell::geometry",
            view_id,
            display_id,
            output = %output.name(),
            width = size.w,
            height = size.h,
            pixel_ratio = output.current_scale().fractional_scale(),
            location = ?output.current_location(),
            "Adding Flutter output view"
        );
        self.loop_handle
            .insert_source(rx_done, move |event, _, data| {
                debug!("add_view_callback_done: {:?}", event);
                if let Msg((event_view_id, added)) = event {
                    if added {
                        let view = VeshellView {
                            view_id: event_view_id,
                            size: (size.w as u32, size.h as u32),
                            swapchain: data
                                .backend_data
                                .new_swapchain(size.w as u32, size.h as u32),
                            next_backing_store_generation: 1,
                            in_flight: HashMap::new(),
                            last_rendered: None,
                            last_rendered_slot: None,
                            last_rendered_sync: SyncPoint::signaled(),
                            last_rendered_mask: FrameMask::default(),
                            last_rendered_generation: None,
                            element_id: Id::new(),
                            damage: DamageBag::default(),
                            unshown_damage: Some(Vec::new()),
                        };
                        data.flutter_engine_mut()
                            .views_management
                            .views
                            .insert(view_id, view);
                        let output = data
                            .space
                            .outputs()
                            .find(|o| {
                                o.user_data().get::<OutputViewIdWrapper>().unwrap().view_id
                                    == view_id
                            })
                            .unwrap();

                        if let Err(err) = data
                            .flutter_engine
                            .as_mut()
                            .unwrap()
                            .resize_view(view_id, output)
                        {
                            tracing::error!(view_id, "Failed to size the added view: {err}");
                        }
                    }
                }
            })
            .unwrap();
        let _result = unsafe {
            FlutterEngineAddView(
                self.handle,
                &FlutterAddViewInfo {
                    struct_size: size_of::<FlutterAddViewInfo>(),
                    view_id,
                    view_metrics: &FlutterWindowMetricsEvent {
                        struct_size: size_of::<FlutterWindowMetricsEvent>(),
                        width: size.w as usize,
                        height: size.h as usize,
                        pixel_ratio: output.current_scale().fractional_scale(),
                        left: 0,
                        top: 0,
                        physical_view_inset_top: 0.,
                        physical_view_inset_right: 0.,
                        physical_view_inset_bottom: 0.,
                        physical_view_inset_left: 0.,
                        display_id,
                        view_id,
                        has_constraints: false,
                        min_width_constraint: 0,
                        min_height_constraint: 0,
                        max_width_constraint: 0,
                        max_height_constraint: 0,
                    },
                    user_data: Box::into_raw(add_view_data) as *mut c_void,
                    add_view_callback: Some(add_view_callback::<BackendData>),
                },
            )
        };

        view_id
    }

    /// Removes the Flutter view for a disconnected output.
    ///
    /// The removal is asynchronous: the backing [`VeshellView`] (and therefore
    /// its swapchain and in-flight slots) is only dropped once the engine
    /// reports the view as removed, as required by the embedder API.
    pub fn remove_view(&mut self, view_id: i64) {
        // A removed view cannot be told it lost focus; forget it so the next
        // focused view is not preceded by an event for a view that is gone.
        if self.focused_view_id == Some(view_id) {
            self.focused_view_id = None;
        }
        let (tx_done, rx_done) = channel::channel::<(i64, bool)>();

        let remove_view_data = Box::new(RemoveViewData { tx_done, view_id });

        self.loop_handle
            .insert_source(rx_done, move |event, _, data| {
                if let Msg((view_id, removed)) = event {
                    if removed {
                        let engine = data.flutter_engine_mut();
                        let removed = engine.views_management.views.remove(&view_id).is_some();
                        engine.view_target_releaser.release(view_id);
                        tracing::info!(
                            target: "veshell::geometry",
                            view_id,
                            removed,
                            remaining_views = engine.views_management.views.len(),
                            "Removed Flutter output view"
                        );
                    } else {
                        tracing::warn!(
                            target: "veshell::geometry",
                            view_id,
                            "Flutter engine did not remove output view"
                        );
                    }
                }
            })
            .unwrap();

        let user_data = Box::into_raw(remove_view_data) as *mut c_void;
        let result = unsafe {
            FlutterEngineRemoveView(
                self.handle,
                &FlutterRemoveViewInfo {
                    struct_size: size_of::<FlutterRemoveViewInfo>(),
                    view_id,
                    user_data,
                    remove_view_callback: Some(remove_view_callback),
                },
            )
        };

        if result != 0 {
            // The engine will not invoke the callback when the request is
            // rejected, so reclaim the view here to avoid leaking its
            // swapchain.
            unsafe { drop(Box::from_raw(user_data as *mut RemoveViewData)) };
            if self.views_management.views.remove(&view_id).is_some() {
                tracing::warn!(
                    target: "veshell::geometry",
                    view_id,
                    error = result,
                    "FlutterEngineRemoveView failed; reclaimed view locally"
                );
            }
        }
    }

    pub fn resize_view(
        &mut self,
        view_id: i64,
        output: &Output,
    ) -> Result<(), Box<dyn std::error::Error>> {
        if let Some(view) = self.views_management.views.get_mut(&view_id) {
            let size = output
                .current_transform()
                .transform_size(output.current_mode().unwrap().size);
            tracing::info!(
                target: "veshell::geometry",
                view_id,
                output = %output.name(),
                width = size.w,
                height = size.h,
                pixel_ratio = output.current_scale().fractional_scale(),
                location = ?output.current_location(),
                "Resizing Flutter output view"
            );
            // send new metrics to flutter engine
            let event = FlutterWindowMetricsEvent {
                struct_size: size_of::<FlutterWindowMetricsEvent>(),
                width: size.w as usize,
                height: size.h as usize,
                pixel_ratio: output.current_scale().fractional_scale(),
                left: 0,
                top: 0,
                physical_view_inset_top: 0.0,
                physical_view_inset_right: 0.0,
                physical_view_inset_bottom: 0.0,
                physical_view_inset_left: 0.0,
                display_id: 0,
                view_id,
                has_constraints: false,
                min_width_constraint: 0,
                min_height_constraint: 0,
                max_width_constraint: 0,
                max_height_constraint: 0,
            };

            let result =
                unsafe { FlutterEngineSendWindowMetricsEvent(self.handle, &event as *const _) };
            if result != 0 {
                return Err(format!("Could not send window metrics event, error {result}").into());
            }
            // Resize events can repeat the current size (window managers send
            // a burst of them); only invalidate the presented frame when the
            // dimensions actually changed, otherwise every burst would blink
            // the desktop black until Flutter renders again.
            let new_size = (size.w as u32, size.h as u32);
            if view.size != new_size {
                view.size = new_size;
                view.swapchain.resize(new_size.0, new_size.1);
                // Texture frames are sized by the pool, so a frame from the
                // previous size must not be composited scaled until Flutter
                // renders again. dmabufs keep the old slot (as before): the
                // renderer scales the last frame while the new one is produced.
                if matches!(view.swapchain, ViewSwapchain::Texture(_)) {
                    if let Some(previous) = view.last_rendered.take() {
                        view.recycle(previous);
                    }
                }
            }
        }
        Ok(())
    }
}

pub unsafe extern "C" fn add_view_callback<BackendData>(result: *const FlutterAddViewResult)
where
    BackendData: Backend + 'static,
{
    debug!("add_view_callback: {:?}", result);
    let result = &*result;
    let add_view_data = &mut *(result.user_data as *mut AddViewData);
    add_view_data
        .tx_done
        .send((add_view_data.view_id, result.added))
        .unwrap();
    debug!("add_view_callback: done");
}

pub unsafe extern "C" fn remove_view_callback(result: *const FlutterRemoveViewResult) {
    debug!("remove_view_callback: {:?}", result);
    let result = &*result;
    let remove_view_data = Box::from_raw(result.user_data as *mut RemoveViewData);
    let _ = remove_view_data
        .tx_done
        .send((remove_view_data.view_id, result.removed));
    debug!("remove_view_callback: done");
}
