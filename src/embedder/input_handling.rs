use std::mem::size_of;

use smithay::backend::input::{
    self, AbsolutePositionEvent, Axis, AxisSource, ButtonState, Event, GestureBeginEvent,
    GestureEndEvent, GesturePinchUpdateEvent, InputBackend, InputTime, PointerAxisEvent,
    PointerButtonEvent, PointerMotionEvent,
};
use smithay::input::pointer::{
    AxisFrame, ButtonEvent, GesturePinchBeginEvent as PointerPinchBeginEvent,
    GesturePinchEndEvent as PointerPinchEndEvent,
    GesturePinchUpdateEvent as PointerPinchUpdateEvent, MotionEvent, RelativeMotionEvent,
};
use smithay::reexports::wayland_server::protocol::wl_pointer;
use smithay::utils::{Logical, Point, Rectangle, SERIAL_COUNTER};
use smithay::wayland::seat::WaylandFocus;
use tracing::debug;

use crate::backend::Backend;
use crate::flutter_engine::embedder::{
    FlutterPointerDeviceKind_kFlutterPointerDeviceKindMouse,
    FlutterPointerDeviceKind_kFlutterPointerDeviceKindTrackpad, FlutterPointerEvent,
    FlutterPointerPhase, FlutterPointerPhase_kDown, FlutterPointerPhase_kHover,
    FlutterPointerPhase_kMove, FlutterPointerPhase_kPanZoomEnd, FlutterPointerPhase_kPanZoomStart,
    FlutterPointerPhase_kPanZoomUpdate, FlutterPointerPhase_kUp,
    FlutterPointerSignalKind_kFlutterPointerSignalKindNone,
    FlutterPointerSignalKind_kFlutterPointerSignalKindScroll,
};
use crate::flutter_engine::view::view_id_for_output;
use crate::flutter_engine::wayland_messages::GestureSwipeEndEventMessage;
use crate::flutter_engine::FlutterEngine;
use crate::focus::PointerFocusTarget;
use crate::settings::DEFAULT_WHEEL_SCROLL_PIXELS_PER_DETENT;
use crate::state::PopupPointerGrab;
use crate::state::State;
use crate::wayland::wayland::get_surface_id;

/// Bounding box of a set of output geometries, in global logical coordinates.
///
/// Absolute pointer devices map onto this box (the result is then confined to
/// the outputs themselves, see [`confine_to_outputs`]). It is derived from the
/// actual output geometry instead of assuming a layout anchored at `(0, 0)` in
/// a single horizontal row, so arbitrary arrangements (vertical stacks, gaps,
/// negative origins) keep every monitor reachable.
fn output_bounds_from(
    geometries: impl Iterator<Item = Rectangle<i32, Logical>>,
) -> Option<Rectangle<i32, Logical>> {
    geometries.reduce(|bounds, geometry| bounds.merge(geometry))
}

/// Closest point to `pos` that lies inside `geometry`.
///
/// Output geometries are half-open (`Rectangle::contains`, and therefore
/// `Space::output_under`, exclude the far edge), so the far edge is clamped
/// to the largest `f64` strictly below it: clamping onto `loc + size` would
/// leave the pointer on no output at all.
fn clamp_into(pos: Point<f64, Logical>, geometry: Rectangle<i32, Logical>) -> Point<f64, Logical> {
    let min_x = geometry.loc.x as f64;
    let min_y = geometry.loc.y as f64;
    let max_x = ((geometry.loc.x + geometry.size.w) as f64)
        .next_down()
        .max(min_x);
    let max_y = ((geometry.loc.y + geometry.size.h) as f64)
        .next_down()
        .max(min_y);
    (pos.x.clamp(min_x, max_x), pos.y.clamp(min_y, max_y)).into()
}

/// Confines `pos` to the union of `geometries`.
///
/// A position already on an output is kept as is; otherwise it is moved to
/// the nearest point of the nearest output. Confining to the outputs
/// themselves rather than to their bounding box keeps the pointer out of the
/// holes of mixed-size layouts, where it would sit on no output and the
/// compositor would lose track of the focused monitor. Returns `pos`
/// unchanged when there is no output.
fn confine_to_outputs(
    pos: Point<f64, Logical>,
    geometries: impl IntoIterator<Item = Rectangle<i32, Logical>>,
) -> Point<f64, Logical> {
    let mut nearest: Option<(f64, Point<f64, Logical>)> = None;
    for geometry in geometries {
        if geometry.to_f64().contains(pos) {
            return pos;
        }
        let candidate = clamp_into(pos, geometry);
        let (dx, dy) = (candidate.x - pos.x, candidate.y - pos.y);
        let distance = dx * dx + dy * dy;
        if nearest.is_none_or(|(best, _)| distance < best) {
            nearest = Some((distance, candidate));
        }
    }
    nearest.map_or(pos, |(_, point)| point)
}

/// Wheel detents covered by one axis of an [`AxisFrame`].
///
/// libinput reports wheel movement either as an angle in degrees (15 or 20
/// degrees per detent, depending on the device) or as a v120 value (always 120
/// across the whole 0..120 range). Preferring v120 keeps every wheel scrolling
/// the same distance per detent; the degrees fallback assumes the common 15
/// degree wheel.
fn wheel_detents(degrees: f64, v120: Option<f64>) -> f64 {
    match v120 {
        Some(v120) if v120 != 0.0 => v120 / 120.0,
        _ => degrees / 15.0,
    }
}

/// Physical pixels a number of wheel detents scrolls.
///
/// `scroll_factor` is `mouseAndTouchpad.wheelScrollFactor`: it scales the
/// shell's default step (`DEFAULT_WHEEL_SCROLL_PIXELS_PER_DETENT` logical
/// pixels). Flutter divides the result by the device pixel ratio, so it is
/// multiplied by the output `scale` here.
fn wheel_physical_pixels(detents: f64, scroll_factor: f64, scale: f64) -> f64 {
    detents * f64::from(DEFAULT_WHEEL_SCROLL_PIXELS_PER_DETENT) * scroll_factor * scale
}

/// Scales the wheel movement forwarded to Wayland/X11 clients by `factor`.
///
/// Client scroll is expressed in toolkit-relative units (`wl_pointer.axis`,
/// where Xwayland and Wayland clients derive "clicks" from v120 = 120 per
/// detent), so it only ever sees the factor, not the shell's pixel step. This
/// matches KWin, Hyprland and labwc, which multiply both the axis value and the
/// v120 value by a `scroll_factor`. Wheels and touchpads have a factor each;
/// continuous scrolling (a trackpoint's) keeps its own scale. The frame is `Copy`, so the caller keeps the unscaled one for Flutter.
fn scale_client_frame(mut frame: AxisFrame, wheel: f64, touchpad: f64) -> AxisFrame {
    let factor = match frame.source {
        Some(AxisSource::Wheel | AxisSource::WheelTilt) => wheel,
        Some(AxisSource::Finger) => touchpad,
        _ => return frame,
    };
    if factor == 1.0 {
        return frame;
    }
    frame.axis.0 *= factor;
    frame.axis.1 *= factor;
    if let Some((x, y)) = frame.v120.as_mut() {
        *x = (*x as f64 * factor).round() as i32;
        *y = (*y as f64 * factor).round() as i32;
    }
    frame
}

/// Where a touchpad pinch goes, decided at its begin event so the receiver
/// sees one complete gesture.
pub enum PinchTarget {
    /// The Wayland client under the pointer, through `zwp_pointer_gestures_v1`.
    Client,
    /// The Flutter shell, as a trackpad pan/zoom on `view_id`, with the pan and
    /// rotation accumulated since the begin event.
    Shell {
        view_id: i64,
        device_id: i32,
        pan_x: f64,
        pan_y: f64,
        rotation: f64,
    },
}

impl<BackendData: Backend> State<BackendData> {
    /// Applies one pointer-motion sample to an active floating move/resize.
    ///
    /// The compositor owns the pointer during either gesture: the client must
    /// not receive the motion, and the resulting placement is updated from the
    /// same sample. Returns whether a gesture consumed the motion.
    fn consume_floating_gesture_motion(
        &mut self,
        pointer_location: Point<f64, Logical>,
        time: InputTime,
    ) -> bool {
        if self.floating_move.is_none() && self.floating_resize.is_none() {
            return false;
        }
        if self.touch_drives_floating_gesture() {
            return false;
        }
        let pointer = self.pointer.clone();
        let focus: Option<(PointerFocusTarget, Point<f64, Logical>)> = None;
        pointer.motion(
            self,
            focus,
            &MotionEvent {
                location: pointer_location,
                serial: SERIAL_COUNTER.next_serial(),
                time,
            },
        );
        if self.floating_move.is_some() {
            self.update_floating_move(pointer_location);
        } else {
            self.update_floating_resize(pointer_location);
        }
        self.register_frame();
        crate::capture::on_pointer_motion_for_recording(self);
        crate::portal::service::on_pointer_motion(self);
        true
    }

    pub fn on_pointer_motion<B: InputBackend>(
        &mut self,
        event: B::PointerMotionEvent,
        device_id: i32,
        _view_id: i64,
    ) where
        BackendData: Backend + 'static,
    {
        self.on_pointer_in_use();
        self.request_render();
        let pointer: smithay::input::pointer::PointerHandle<State<BackendData>> =
            self.pointer.clone();
        let mut pointer_location = self.pointer.current_location();

        // While a screenshot session is active the desktop is frozen: the
        // pointer only drives the native selection, nothing is sent to
        // Flutter or Wayland clients. The Smithay pointer keeps its frozen
        // position; the session accumulates the deltas itself.
        if self.capture_state.session.is_some() {
            crate::capture::capture_pointer_motion_delta(self, event.delta());
            return;
        }

        // The game owns the pointer while it is active: derive the focus from
        // its own surface so a stray shell update cannot starve it of motion.
        if self.gaming_input_active() {
            self.pointer_focus = self.gaming_pointer_focus();
        }

        // clamp to screen limits
        pointer_location = self.clamp_coords(pointer_location);

        // A floating move/resize owns the pointer like a compositor grab: do
        // not forward the motion to the client while the window follows it.
        if self.floating_move.is_some() || self.floating_resize.is_some() {
            let location = self.clamp_coords(pointer_location + event.delta());
            self.consume_floating_gesture_motion(location, event.time());
            return;
        }

        // A locked pointer stays put and only reports relative motion; a
        // confined one stays inside its surface.
        let target = self.clamp_coords(pointer_location + event.delta());
        let Some(target) = self.constrain_pointer_motion(
            pointer_location,
            target,
            Some(RelativeMotionEvent {
                delta: event.delta(),
                delta_unaccel: event.delta_unaccel(),
                time: event.time(),
            }),
        ) else {
            self.register_frame();
            return;
        };
        pointer_location = target;

        pointer.motion(
            self,
            self.client_pointer_focus(),
            &MotionEvent {
                location: pointer_location,
                serial: SERIAL_COUNTER.next_serial(),
                time: event.time(),
            },
        );
        self.update_pointer_constraint(self.keyboard_focus_surface());
        self.register_frame();
        // The pointer moved: a live recording and any embedded-cursor screen
        // cast on this output need a fresh frame even when the desktop under
        // them is otherwise unchanged.
        crate::capture::on_pointer_motion_for_recording(self);
        crate::portal::service::on_pointer_motion(self);

        if self.gaming_input_active() {
            return;
        }
        let current_view_id = self.view_id_under_pointer();
        let view_id = if self
            .flutter_engine()
            .mouse_button_tracker
            .are_any_buttons_pressed()
        {
            self.pointer_gesture_view_id.or(current_view_id)
        } else {
            current_view_id
        };
        let Some(view_id) = view_id else {
            debug!("dropping pointer motion: pointer is not over a mapped output");
            return;
        };
        self.send_motion_event(device_id, view_id)
    }

    pub fn on_pointer_motion_absolute<B: InputBackend>(
        &mut self,
        event: B::PointerMotionAbsoluteEvent,
        device_id: i32,
        _view_id: i64,
    ) where
        BackendData: Backend + 'static,
    {
        self.on_pointer_in_use();
        self.request_render();
        let serial = SERIAL_COUNTER.next_serial();
        let Some(bounds) = self.output_bounds() else {
            debug!("dropping absolute pointer motion: no mapped output");
            return;
        };

        // Map the normalised absolute position onto the outputs' bounding box,
        // which is not necessarily anchored at (0, 0).
        let max_x = bounds.size.w;
        let max_y = bounds.size.h;
        let mut pointer_location = (
            bounds.loc.x as f64 + event.x_transformed(max_x),
            bounds.loc.y as f64 + event.y_transformed(max_y),
        )
            .into();

        // clamp to screen limits
        pointer_location = self.clamp_coords(pointer_location);

        if self.capture_state.session.is_some() {
            crate::capture::capture_pointer_motion_to(self, pointer_location);
            return;
        }

        // See `on_pointer_motion`: keep the active game's pointer focus derived
        // from its surface.
        if self.gaming_input_active() {
            self.pointer_focus = self.gaming_pointer_focus();
        }

        // See `on_pointer_motion`: an active floating gesture consumes the
        // motion instead of forwarding it to the client.
        if self.consume_floating_gesture_motion(pointer_location, event.time()) {
            return;
        }

        // See `on_pointer_motion`: an absolute device moving a locked pointer
        // reports the distance as relative motion, and a confined one stays
        // inside its surface.
        let current_location = self.pointer.current_location();
        let delta = pointer_location - current_location;
        let Some(target) = self.constrain_pointer_motion(
            current_location,
            pointer_location,
            Some(RelativeMotionEvent {
                delta,
                delta_unaccel: delta,
                time: event.time(),
            }),
        ) else {
            self.register_frame();
            return;
        };
        pointer_location = target;

        let pointer = self.pointer.clone();
        pointer.motion(
            self,
            self.client_pointer_focus(),
            &MotionEvent {
                location: pointer_location,
                serial,
                time: event.time(),
            },
        );
        self.update_pointer_constraint(self.keyboard_focus_surface());
        self.register_frame();
        // See `on_pointer_motion`: refresh live recording and embedded-cursor
        // screen-cast pointer frames.
        crate::capture::on_pointer_motion_for_recording(self);
        crate::portal::service::on_pointer_motion(self);
        if self.gaming_input_active() {
            return;
        }
        let current_view_id = self.view_id_under_pointer();
        let view_id = if self
            .flutter_engine()
            .mouse_button_tracker
            .are_any_buttons_pressed()
        {
            self.pointer_gesture_view_id.or(current_view_id)
        } else {
            current_view_id
        };
        let Some(view_id) = view_id else {
            debug!("dropping pointer motion: pointer is not over a mapped output");
            return;
        };
        self.send_motion_event(device_id, view_id)
    }

    pub fn on_pointer_button<B: InputBackend>(
        &mut self,
        event: B::PointerButtonEvent,
        device_id: i32,
        view_id: Option<i64>,
    ) where
        BackendData: Backend + 'static,
    {
        self.on_pointer_in_use();
        self.request_render();
        // While a screenshot session is active the drag is native: the
        // button never reaches the frozen desktop below. Positions come
        // from the session's own tracking (the Smithay pointer is frozen).
        if self.capture_state.session.is_some() {
            let button_code = event.button_code();
            if event.state() == ButtonState::Pressed {
                crate::capture::capture_pointer_press(self, button_code);
            } else {
                crate::capture::capture_pointer_release(self, button_code);
            }
            return;
        }

        // Gaming mode forwards the button straight to the client. It must not
        // touch the Flutter button tracker: those events never reach Flutter,
        // and a press tracked here would desync the next Flutter event.
        if self.gaming_input_active() {
            let state = wl_pointer::ButtonState::from(event.state());

            let pointer = self.pointer.clone();
            pointer.button(
                self,
                &ButtonEvent {
                    button: event.button_code(),
                    state: state.try_into().unwrap(),
                    serial: SERIAL_COUNTER.next_serial(),
                    time: event.time(),
                },
            );
            pointer.frame(self);
            return;
        }

        let had_buttons_pressed = self
            .flutter_engine()
            .mouse_button_tracker
            .are_any_buttons_pressed();
        // X11 does not report XGrabPointer. The only observable start of an
        // override-redirect popup drag is the button press on its surface;
        // record that owner so Flutter hover cannot steal the pointer basis
        // while the configure stream drives the popup.
        if event.state() == ButtonState::Pressed {
            self.popup_pointer_grab = self.pointer_focus.as_ref().and_then(|(target, _)| {
                target.wl_surface().and_then(|surface| {
                    let surface_id = get_surface_id(&surface);
                    self.meta_window_state
                        .meta_popup_id_per_surface_id
                        .contains_key(&surface_id)
                        .then_some(PopupPointerGrab { surface_id })
                })
            });
        }
        // A click is what moves the keyboard to another monitor; moving the
        // pointer across does not. The view is focused before the press
        // reaches Flutter, so the press lands in a view that already owns the
        // keyboard.
        if event.state() == ButtonState::Pressed && !had_buttons_pressed {
            self.focus_view_under_pointer();
        }
        let event_view_id = self.pointer_gesture_view_id.or(view_id);
        let phase = if event.state() == ButtonState::Pressed {
            let _ = self
                .flutter_engine_mut()
                .mouse_button_tracker
                .press(event.button_code() as u16);
            if had_buttons_pressed {
                FlutterPointerPhase_kMove
            } else {
                self.pointer_gesture_view_id = event_view_id;
                FlutterPointerPhase_kDown
            }
        } else {
            let _ = self
                .flutter_engine_mut()
                .mouse_button_tracker
                .release(event.button_code() as u16);
            if self
                .flutter_engine()
                .mouse_button_tracker
                .are_any_buttons_pressed()
            {
                FlutterPointerPhase_kMove
            } else {
                FlutterPointerPhase_kUp
            }
        };
        if event.state() == ButtonState::Released
            && !self
                .flutter_engine()
                .mouse_button_tracker
                .are_any_buttons_pressed()
        {
            self.pointer_gesture_view_id = None;
            self.popup_pointer_grab = None;
            if !self.touch_drives_floating_gesture() {
                self.end_floating_move();
                self.end_floating_resize();
            }
        }
        // The button tracker is updated above even when there is no view, so a
        // button released between outputs cannot get stuck. Only the Flutter
        // event is dropped, so input never reaches an unrelated view.
        let Some(event_view_id) = event_view_id else {
            debug!("dropping pointer button: pointer is not over a mapped output");
            return;
        };
        let Some(scale) = self.scale_for_view(event_view_id) else {
            debug!(
                view_id = event_view_id,
                "dropping pointer button: no output owns view"
            );
            return;
        };
        let Some(pointer_location) = self.relative_pointer_location_for_view(event_view_id) else {
            debug!(
                view_id = event_view_id,
                "dropping pointer button: no geometry for view output"
            );
            return;
        };
        self.flutter_engine()
            .send_pointer_event(FlutterPointerEvent {
                struct_size: size_of::<FlutterPointerEvent>(),
                phase,
                timestamp: FlutterEngine::<BackendData>::current_time_us() as usize,
                x: pointer_location.x * scale,
                y: pointer_location.y * scale,
                device: device_id,
                signal_kind: FlutterPointerSignalKind_kFlutterPointerSignalKindNone,
                scroll_delta_x: 0.0,
                scroll_delta_y: 0.0,
                device_kind: FlutterPointerDeviceKind_kFlutterPointerDeviceKindMouse,
                buttons: self
                    .flutter_engine()
                    .mouse_button_tracker
                    .get_flutter_button_bitmask(),
                pan_x: 0.0,
                pan_y: 0.0,
                scale: 1.0,
                rotation: 0.0,
                view_id: event_view_id,
                pressure: 0.0,
                pressure_min: 0.0,
                pressure_max: 0.0,
            })
            .unwrap();
    }

    pub fn on_pointer_axis<B: InputBackend>(
        &mut self,
        event: B::PointerAxisEvent,
        device_id: i32,
        view_id: Option<i64>,
    ) where
        BackendData: Backend + 'static,
    {
        self.on_pointer_in_use();
        self.request_render();
        // Scroll events are irrelevant while the desktop is frozen for a
        // screenshot selection.
        if self.capture_state.session.is_some() {
            return;
        }
        let horizontal_amount = event.amount(input::Axis::Horizontal).unwrap_or_else(|| {
            event.amount_v120(input::Axis::Horizontal).unwrap_or(0.0) / 120. * 15.
        });
        let vertical_amount = event.amount(input::Axis::Vertical).unwrap_or_else(|| {
            event.amount_v120(input::Axis::Vertical).unwrap_or(0.0) / 120. * 15.
        });
        let horizontal_amount_discrete = event.amount_v120(input::Axis::Horizontal);
        let vertical_amount_discrete = event.amount_v120(input::Axis::Vertical);

        let mut frame = AxisFrame::new(event.time()).source(event.source());
        if horizontal_amount != 0.0 {
            frame = frame
                .relative_direction(Axis::Horizontal, event.relative_direction(Axis::Horizontal));
            frame = frame.value(Axis::Horizontal, horizontal_amount);
            if let Some(discrete) = horizontal_amount_discrete {
                frame = frame.v120(Axis::Horizontal, discrete as i32);
            }
        }
        if vertical_amount != 0.0 {
            frame =
                frame.relative_direction(Axis::Vertical, event.relative_direction(Axis::Vertical));
            frame = frame.value(Axis::Vertical, vertical_amount);
            if let Some(discrete) = vertical_amount_discrete {
                frame = frame.v120(Axis::Vertical, discrete as i32);
            }
        }
        if event.source() == AxisSource::Finger {
            if event.amount(Axis::Horizontal) == Some(0.0) {
                frame = frame.stop(Axis::Horizontal);
            }
            if event.amount(Axis::Vertical) == Some(0.0) {
                frame = frame.stop(Axis::Vertical);
            }
        }

        let pointer = self.pointer.clone();
        // Client apps get the wheel factor too (see
        // `scale_client_frame`). The unscaled `frame` is kept for Flutter
        // below.
        let client_frame =
            scale_client_frame(frame, self.wheel_scroll_factor, self.touchpad_scroll_factor);
        if !self.is_locked() {
            pointer.axis(self, client_frame);
            self.register_frame();
        }

        // Gaming mode already delivered the axis to the focused client; keep it
        // out of Flutter, like motion and buttons.
        if self.gaming_input_active() {
            return;
        }

        // Flutter distinguish Mouse and Trackpad scrolls, so we need to send a separate event for each
        if event.source() == AxisSource::Wheel || event.source() == AxisSource::WheelTilt {
            let Some(view_id) = view_id else {
                debug!("dropping wheel scroll: pointer is not over a mapped output");
                return;
            };
            let Some(pointer_location) = self.relative_pointer_location_for_view(view_id) else {
                debug!(
                    view_id,
                    "dropping wheel scroll: no geometry for view output"
                );
                return;
            };
            let Some(scale) = self.scale_for_view(view_id) else {
                debug!(view_id, "dropping wheel scroll: no output owns view");
                return;
            };
            // Flutter receives physical pixels and scales them down itself, so
            // the wheel detents are converted to physical pixels here: one
            // detent is `DEFAULT_WHEEL_SCROLL_PIXELS_PER_DETENT` logical pixels
            // scaled by `wheelScrollFactor`, i.e. that many physical pixels at
            // `scale`.
            let scroll_factor = self.wheel_scroll_factor;
            let detents_x = wheel_detents(frame.axis.0, frame.v120.map(|(x, _)| x as f64));
            let detents_y = wheel_detents(frame.axis.1, frame.v120.map(|(_, y)| y as f64));
            self.flutter_engine()
                .send_pointer_event(FlutterPointerEvent {
                    struct_size: size_of::<FlutterPointerEvent>(),
                    phase: if self
                        .flutter_engine()
                        .mouse_button_tracker
                        .are_any_buttons_pressed()
                    {
                        FlutterPointerPhase_kMove
                    } else {
                        FlutterPointerPhase_kDown
                    },
                    timestamp: FlutterEngine::<BackendData>::current_time_us() as usize,
                    x: pointer_location.x * scale,
                    y: pointer_location.y * scale,
                    device: device_id,
                    signal_kind: FlutterPointerSignalKind_kFlutterPointerSignalKindScroll,
                    scroll_delta_x: wheel_physical_pixels(detents_x, scroll_factor, scale),
                    scroll_delta_y: wheel_physical_pixels(detents_y, scroll_factor, scale),
                    device_kind: FlutterPointerDeviceKind_kFlutterPointerDeviceKindMouse,
                    buttons: self
                        .flutter_engine()
                        .mouse_button_tracker
                        .get_flutter_button_bitmask(),
                    pan_x: 0.0,
                    pan_y: 0.0,
                    scale: 1.0,
                    rotation: 0.0,
                    view_id,
                    pressure: 0.0,
                    pressure_min: 0.0,
                    pressure_max: 0.0,
                })
                .unwrap();
        } else {
            // For Trackpad Flutter expect a PanZoom event
            if (frame.stop.0 && frame.stop.1)
                && self
                    .flutter_engine()
                    .trackpad_scrolling_manager
                    .trackpad_scrolling
            {
                self.flutter_engine_mut()
                    .trackpad_scrolling_manager
                    .stop_scrolling();

                let gesture_view_id = self.pointer_gesture_view_id.or(view_id);
                self.send_pointer_pan_zoom_event(
                    device_id,
                    FlutterPointerPhase_kPanZoomEnd,
                    0.,
                    0.,
                    1.,
                    0.,
                    gesture_view_id,
                );
                self.pointer_gesture_view_id = None;
            } else {
                let started = !self
                    .flutter_engine()
                    .trackpad_scrolling_manager
                    .trackpad_scrolling;
                if started {
                    self.flutter_engine_mut()
                        .trackpad_scrolling_manager
                        .start_scrolling();
                    self.pointer_gesture_view_id = view_id;
                }
                let gesture_view_id = self.pointer_gesture_view_id.or(view_id);
                if started {
                    self.send_pointer_pan_zoom_event(
                        device_id,
                        FlutterPointerPhase_kPanZoomStart,
                        0.,
                        0.,
                        1.,
                        0.,
                        gesture_view_id,
                    );
                }
                // Button scrolling (trackpoints) comes here too, unscaled.
                let factor = if event.source() == AxisSource::Finger {
                    self.touchpad_scroll_factor
                } else {
                    1.0
                };
                self.flutter_engine_mut()
                    .trackpad_scrolling_manager
                    .update_pan(
                        event.amount(Axis::Horizontal).unwrap_or(0.0) * factor,
                        event.amount(Axis::Vertical).unwrap_or(0.0) * factor,
                    );
                self.send_pointer_pan_zoom_event(
                    device_id,
                    FlutterPointerPhase_kPanZoomUpdate,
                    self.flutter_engine().trackpad_scrolling_manager.pan_x,
                    self.flutter_engine().trackpad_scrolling_manager.pan_y,
                    1.,
                    0.,
                    gesture_view_id,
                );
            }
        }
    }

    /// Starts a pinch gesture and decides, once, where it goes: the Wayland
    /// client under the pointer (`zwp_pointer_gesture_pinch_v1`: zoom, rotate)
    /// or, over the shell's own UI, Flutter as a trackpad pan/zoom (an
    /// `InteractiveViewer` or a scale gesture recognizer zooms with it).
    pub fn on_gesture_pinch_begin<B: InputBackend>(
        &mut self,
        event: B::GesturePinchBeginEvent,
        device_id: i32,
        view_id: Option<i64>,
    ) {
        self.pinch_target = None;
        if self.client_pointer_focus().is_some() {
            if !self.client_gestures_allowed() {
                return;
            }
            self.pinch_target = Some(PinchTarget::Client);
            let pointer = self.pointer.clone();
            pointer.gesture_pinch_begin(
                self,
                &PointerPinchBeginEvent {
                    serial: SERIAL_COUNTER.next_serial(),
                    time: event.time(),
                    fingers: event.fingers(),
                },
            );
        } else if let Some(view_id) = view_id {
            self.pinch_target = Some(PinchTarget::Shell {
                view_id,
                device_id,
                pan_x: 0.,
                pan_y: 0.,
                rotation: 0.,
            });
            self.send_pointer_pan_zoom_event(
                device_id,
                FlutterPointerPhase_kPanZoomStart,
                0.,
                0.,
                1.,
                0.,
                Some(view_id),
            );
        }
    }

    pub fn on_gesture_pinch_update<B: InputBackend>(&mut self, event: B::GesturePinchUpdateEvent) {
        match &mut self.pinch_target {
            None => {}
            Some(PinchTarget::Client) => {
                if !self.client_gestures_allowed() {
                    // The session locked or a screenshot selection started
                    // mid-pinch: close the client's gesture.
                    self.pinch_target = None;
                    self.end_client_pinch(event.time(), true);
                    return;
                }
                let pointer = self.pointer.clone();
                pointer.gesture_pinch_update(
                    self,
                    &PointerPinchUpdateEvent {
                        time: event.time(),
                        delta: (event.delta_x(), event.delta_y()).into(),
                        scale: event.scale(),
                        rotation: event.rotation(),
                    },
                );
            }
            Some(PinchTarget::Shell {
                view_id,
                device_id,
                pan_x,
                pan_y,
                rotation,
            }) => {
                // Flutter wants the pan and the rotation (in radians) since
                // the start of the gesture; libinput reports them per event.
                // libinput's scale is already relative to the start.
                *pan_x += event.delta_x();
                *pan_y += event.delta_y();
                *rotation += event.rotation().to_radians();
                let (view_id, device_id, pan_x, pan_y, rotation) =
                    (*view_id, *device_id, *pan_x, *pan_y, *rotation);
                self.send_pointer_pan_zoom_event(
                    device_id,
                    FlutterPointerPhase_kPanZoomUpdate,
                    pan_x,
                    pan_y,
                    event.scale(),
                    rotation,
                    Some(view_id),
                );
            }
        }
    }

    pub fn on_gesture_pinch_end<B: InputBackend>(&mut self, event: B::GesturePinchEndEvent) {
        match self.pinch_target.take() {
            None => {}
            Some(PinchTarget::Client) => {
                let cancelled = event.cancelled() || !self.client_gestures_allowed();
                self.end_client_pinch(event.time(), cancelled);
            }
            Some(PinchTarget::Shell {
                view_id, device_id, ..
            }) => {
                self.send_pointer_pan_zoom_event(
                    device_id,
                    FlutterPointerPhase_kPanZoomEnd,
                    0.,
                    0.,
                    1.,
                    0.,
                    Some(view_id),
                );
            }
        }
    }

    /// Ends the client's pinch, also used to cancel it when the session state
    /// changes mid-gesture.
    fn end_client_pinch(&mut self, time: InputTime, cancelled: bool) {
        let pointer = self.pointer.clone();
        pointer.gesture_pinch_end(
            self,
            &PointerPinchEndEvent {
                serial: SERIAL_COUNTER.next_serial(),
                time,
                cancelled,
            },
        );
    }

    /// Closes the swipe forwarded to the shell with a cancelled end, so it is
    /// not committed.
    pub fn cancel_shell_swipe(&mut self, time: u32) {
        let Some(fingers) = self.shell_swipe_fingers.take() else {
            return;
        };
        self.flutter_engine_mut()
            .platform_method_channel
            .invoke_method(
                "gesture_swipe_end",
                Some(Box::new(serde_json::json!(GestureSwipeEndEventMessage {
                    time,
                    fingers,
                    cancelled: true,
                }))),
                None,
            );
    }

    /// Pointer focus for the window that owns the input in gaming mode.
    ///
    /// Derived from the gaming window's own surface instead of trusting the
    /// stored `pointer_focus`: as long as the game owns the output it is the
    /// only valid pointer target, so motion and buttons keep flowing even if a
    /// shell-side focus update slipped through.
    pub(crate) fn gaming_pointer_focus(&self) -> Option<(PointerFocusTarget, Point<f64, Logical>)> {
        let meta_window_id = self.meta_window_state.meta_window_in_gaming_mode.as_ref()?;
        let meta_window = self.meta_window_state.meta_windows.get(meta_window_id)?;
        let surface = self.surfaces.get(&meta_window.surface_id)?;
        let origin = meta_window
            .current_output
            .as_deref()
            .and_then(|name| self.space.outputs().find(|output| output.name() == name))
            .and_then(|output| self.space.output_geometry(output))
            .map(|geometry| geometry.loc.to_f64())
            .unwrap_or_else(|| (0.0, 0.0).into());
        Some((PointerFocusTarget::from(surface), origin))
    }

    /// Shifts the stored pointer origin for a surface.
    ///
    /// Used when an override-redirect popup moves itself: its Flutter render
    /// origin moves by the same delta as the native popup, and the client uses
    /// pointer-relative coordinates to decide its next position. A stale origin
    /// there feeds the movement back into the popup and makes it accelerate.
    pub(crate) fn translate_pointer_focus_offset_for_surface(
        &mut self,
        surface_id: u64,
        dx: f64,
        dy: f64,
    ) {
        if dx == 0.0 && dy == 0.0 {
            return;
        }
        let Some(surface) = self.surfaces.get(&surface_id) else {
            return;
        };
        let Some((target, offset)) = self.pointer_focus.as_ref() else {
            return;
        };
        if target.wl_surface().as_deref() != Some(surface) {
            return;
        }
        let target = target.clone();
        self.pointer_focus = Some((target, Point::from((offset.x + dx, offset.y + dy))));
    }

    /// Re-drives the Smithay pointer with the current `pointer_focus`.
    ///
    /// Flutter is the authority on which surface is under the cursor, but
    /// Smithay only learns about a focus change through `PointerHandle::motion`.
    /// When a window slides under a stationary cursor (keyboard window or
    /// workspace navigation), Flutter reports the new surface without any
    /// physical motion. Without this refresh Smithay keeps routing `axis`
    /// (scroll), `button` and frames to the previously focused surface until
    /// the user moves the pointer.
    pub(crate) fn refresh_pointer_focus(&mut self)
    where
        BackendData: Backend + 'static,
    {
        let pointer = self.pointer.clone();
        let focus = self.client_pointer_focus();
        let event = MotionEvent {
            location: pointer.current_location(),
            serial: SERIAL_COUNTER.next_serial(),
            time: InputTime::now(),
        };
        pointer.motion(self, focus, &event);
        self.update_pointer_constraint(self.keyboard_focus_surface());
        self.register_frame();
    }

    fn register_frame(&mut self) {
        if self.pointer_frame_pending {
            return;
        }
        self.loop_handle.insert_idle(move |data| {
            data.pointer.clone().frame(data);
            data.pointer_frame_pending = false;
        });
        self.pointer_frame_pending = true;
    }

    /// Bounding box of every mapped output, in global logical coordinates.
    ///
    /// Absolute pointer devices map onto this box; see [`output_bounds_from`].
    fn output_bounds(&self) -> Option<Rectangle<i32, Logical>> {
        output_bounds_from(
            self.space
                .outputs()
                .filter_map(|output| self.space.output_geometry(output)),
        )
    }

    fn clamp_coords(&mut self, pos: Point<f64, Logical>) -> Point<f64, Logical>
    where
        BackendData: Backend + 'static,
    {
        // While a game owns the pointer it stays on the game's output: letting
        // it cross to another monitor would re-show the cursor there and hand
        // the other desktop a stray pointer.
        if let Some(bounds) = self.gaming_output_bounds() {
            return confine_to_outputs(pos, [bounds]);
        }
        confine_to_outputs(
            pos,
            self.space
                .outputs()
                .filter_map(|output| self.space.output_geometry(output)),
        )
    }

    /// Geometry of the output the active game owns, if any.
    pub(crate) fn gaming_output_bounds(&self) -> Option<Rectangle<i32, Logical>> {
        let meta_window_id = self.meta_window_state.meta_window_in_gaming_mode.as_ref()?;
        let meta_window = self.meta_window_state.meta_windows.get(meta_window_id)?;
        let output = meta_window
            .current_output
            .as_deref()
            .and_then(|name| self.space.outputs().find(|output| output.name() == name))?;
        self.space.output_geometry(output)
    }

    /// Fractional scale of the output that owns `view_id`, if any.
    pub(crate) fn scale_for_view(&self, view_id: i64) -> Option<f64> {
        self.space
            .outputs()
            .find(|output| view_id_for_output(output) == Some(view_id))
            .map(|output| output.current_scale().fractional_scale())
    }

    /// Logical geometry of the output that owns `view_id`, if any.
    pub(crate) fn geometry_for_view(&self, view_id: i64) -> Option<Rectangle<i32, Logical>> {
        self.space
            .outputs()
            .find(|output| view_id_for_output(output) == Some(view_id))
            .and_then(|output| self.space.output_geometry(output))
    }

    /// Maps a location on an output that mirrors another one to the same
    /// relative spot of the mirrored output. Other locations are kept.
    pub(crate) fn mirrored_location(&self, location: Point<f64, Logical>) -> Point<f64, Logical> {
        let map = || {
            let follower = self.space.output_under(location).next()?;
            let source = self.mirror_source(follower)?;
            let from = self.space.output_geometry(follower)?.to_f64();
            let to = self.space.output_geometry(&source)?.to_f64();
            if from.size.w <= 0.0 || from.size.h <= 0.0 {
                return None;
            }
            Some(Point::from((
                to.loc.x + (location.x - from.loc.x) / from.size.w * to.size.w,
                to.loc.y + (location.y - from.loc.y) / from.size.h * to.size.h,
            )))
        };
        map().unwrap_or(location)
    }

    /// The view of the output at `location`, if any.
    pub(crate) fn view_id_at(&self, location: Point<f64, Logical>) -> Option<i64> {
        view_id_for_output(self.space.output_under(location).next()?)
    }

    /// Pointer location relative to the output that owns `view_id`.
    ///
    /// Returns `None` when no mapped output owns the view (the view was torn
    /// down, or the connector is leased), so input is dropped instead of being
    /// routed with coordinates taken from an unrelated output.
    fn relative_pointer_location_for_view(&self, view_id: i64) -> Option<Point<f64, Logical>> {
        let location = self.pointer.current_location();

        // When `view_id` belongs to a monitor mirrored by the output under the
        // pointer, map the pointer proportionally from the follower's logical
        // box to the source's so input lands at the same relative spot.
        if let Some(follower) = self.space.output_under(location).next() {
            if let Some(source) = self.mirror_source(follower) {
                if view_id_for_output(&source) == Some(view_id) {
                    let follower_geometry = self.space.output_geometry(follower)?.to_f64();
                    let source_geometry = self.space.output_geometry(&source)?.to_f64();
                    if follower_geometry.size.w > 0.0 && follower_geometry.size.h > 0.0 {
                        let nx = (location.x - follower_geometry.loc.x) / follower_geometry.size.w;
                        let ny = (location.y - follower_geometry.loc.y) / follower_geometry.size.h;
                        return Some(
                            (nx * source_geometry.size.w, ny * source_geometry.size.h).into(),
                        );
                    }
                }
            }
        }

        let output_geometry = self
            .space
            .outputs()
            .find(|output| view_id_for_output(output) == Some(view_id))
            .and_then(|output| self.space.output_geometry(output))?
            .to_f64();
        Some(
            (
                location.x - output_geometry.loc.x,
                location.y - output_geometry.loc.y,
            )
                .into(),
        )
    }

    pub(crate) fn view_id_under_pointer(&self) -> Option<i64> {
        let output = self
            .space
            .output_under(self.pointer.current_location())
            .next()?;
        // A mirroring output routes input to the monitor it mirrors.
        let target = self.mirror_source(output).unwrap_or_else(|| output.clone());
        view_id_for_output(&target)
    }

    /// Makes the output view under the pointer the platform-focused view.
    ///
    /// This is the compositor side of the keyboard's monitor: a click on a
    /// monitor focuses it even when no Flutter widget focus transition
    /// happens, so the keyboard follows the click, never the pointer's motion
    /// alone (unless the focus follows the pointer, which the shell asks for
    /// through the engine; it tracks the monitor under the pointer separately, for
    /// placement). The engine is only notified when the view actually changes.
    ///
    /// A pointer over no output (outputs not mapped yet, or a stale position
    /// right after an output went away) keeps the current focus: unfocusing
    /// every view would make Flutter park focus on its root scope, leaving no
    /// widget to receive keystrokes or the shell's hotkeys.
    pub(crate) fn focus_view_under_pointer(&mut self) {
        let Some(view_id) = self.view_id_under_pointer() else {
            return;
        };
        self.flutter_engine_mut().set_focused_view(Some(view_id));
    }

    /// Gives the keyboard a monitor again when the one holding it went away.
    ///
    /// Monitor focus only moves on a click, so an unplugged monitor would
    /// otherwise keep the keyboard until the next click: the monitor under the
    /// pointer takes it, or the first remaining one.
    pub(crate) fn refocus_view_if_gone(&mut self) {
        let mapped_view_ids = self
            .space
            .outputs()
            .filter_map(|output| {
                let target = self.mirror_source(output).unwrap_or_else(|| output.clone());
                view_id_for_output(&target)
            })
            .collect::<Vec<_>>();
        let focused = self.flutter_engine().focused_view_id();
        if focused.is_some_and(|view_id| mapped_view_ids.contains(&view_id)) {
            return;
        }
        let Some(view_id) = self
            .view_id_under_pointer()
            .or_else(|| mapped_view_ids.first().copied())
        else {
            return;
        };
        self.flutter_engine_mut().set_focused_view(Some(view_id));
    }

    fn send_motion_event(&mut self, device_id: i32, view_id: i64)
    where
        BackendData: Backend + 'static,
    {
        let Some(scale) = self.scale_for_view(view_id) else {
            debug!(view_id, "dropping pointer motion: no output owns view");
            return;
        };
        let Some(location) = self.relative_pointer_location_for_view(view_id) else {
            debug!(
                view_id,
                "dropping pointer motion: no geometry for view output"
            );
            return;
        };

        self.flutter_engine()
            .send_pointer_event(FlutterPointerEvent {
                struct_size: size_of::<FlutterPointerEvent>(),
                phase: if self
                    .flutter_engine()
                    .mouse_button_tracker
                    .are_any_buttons_pressed()
                {
                    FlutterPointerPhase_kMove
                } else {
                    FlutterPointerPhase_kHover
                },
                timestamp: FlutterEngine::<BackendData>::current_time_us() as usize,
                x: location.x * scale,
                y: location.y * scale,
                device: device_id,
                signal_kind: FlutterPointerSignalKind_kFlutterPointerSignalKindNone,
                scroll_delta_x: 0.0,
                scroll_delta_y: 0.0,
                device_kind: FlutterPointerDeviceKind_kFlutterPointerDeviceKindMouse,
                buttons: self
                    .flutter_engine()
                    .mouse_button_tracker
                    .get_flutter_button_bitmask(),
                pan_x: 0.0,
                pan_y: 0.0,
                scale: 1.0,
                rotation: 0.0,
                view_id,
                pressure: 0.0,
                pressure_min: 0.0,
                pressure_max: 0.0,
            })
            .unwrap();
    }

    fn send_pointer_pan_zoom_event(
        &mut self,
        device_id: i32,
        phase: FlutterPointerPhase,
        pan_x: f64,
        pan_y: f64,
        scale: f64,
        rotation: f64,
        view_id: Option<i64>,
    ) {
        let Some(view_id) = view_id else {
            debug!("dropping pointer pan/zoom: pointer is not over a mapped output");
            return;
        };
        let Some(view_scale) = self.scale_for_view(view_id) else {
            debug!(view_id, "dropping pointer pan/zoom: no output owns view");
            return;
        };
        let Some(location) = self.relative_pointer_location_for_view(view_id) else {
            debug!(
                view_id,
                "dropping pointer pan/zoom: no geometry for view output"
            );
            return;
        };
        // libinput reports touchpad and pinch deltas in logical units (the same
        // space as pointer motion). Flutter divides the pan/zoom payload by the
        // device pixel ratio, so it has to be turned into physical pixels here,
        // exactly like the pointer position.
        self.flutter_engine()
            .send_pointer_event(FlutterPointerEvent {
                struct_size: size_of::<FlutterPointerEvent>(),
                phase,
                timestamp: FlutterEngine::<BackendData>::current_time_us() as usize,
                x: location.x * view_scale,
                y: location.y * view_scale,
                device: device_id,
                signal_kind: FlutterPointerSignalKind_kFlutterPointerSignalKindNone,
                scroll_delta_x: 0.0,
                scroll_delta_y: 0.0,
                device_kind: FlutterPointerDeviceKind_kFlutterPointerDeviceKindTrackpad,
                buttons: 0,
                pan_x: pan_x * view_scale,
                pan_y: pan_y * view_scale,
                // The Flutter pan/zoom `scale` is a gesture scale (1.0 means no
                // scaling): the pinch's, never the output scale, which Flutter
                // would read as a pinch.
                scale,
                rotation,
                view_id,
                pressure: 0.0,
                pressure_min: 0.0,
                pressure_max: 0.0,
            })
            .unwrap();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rect(x: i32, y: i32, w: i32, h: i32) -> Rectangle<i32, Logical> {
        Rectangle::new((x, y).into(), (w, h).into())
    }

    #[test]
    fn bounds_span_a_horizontal_row() {
        let bounds =
            output_bounds_from([rect(0, 0, 1920, 1080), rect(1920, 0, 2560, 1440)].into_iter());

        assert_eq!(bounds, Some(rect(0, 0, 4480, 1440)));
    }

    #[test]
    fn bounds_span_a_vertical_stack() {
        let bounds =
            output_bounds_from([rect(0, 0, 1920, 1080), rect(0, 1080, 1920, 1080)].into_iter());

        assert_eq!(bounds, Some(rect(0, 0, 1920, 2160)));
    }

    #[test]
    fn bounds_include_a_negative_origin() {
        let bounds =
            output_bounds_from([rect(-1920, 0, 1920, 1080), rect(0, 0, 1920, 1080)].into_iter());

        assert_eq!(bounds, Some(rect(-1920, 0, 3840, 1080)));
    }

    #[test]
    fn bounds_are_none_without_outputs() {
        assert_eq!(output_bounds_from([].into_iter()), None);
    }

    fn on_some_output(pos: Point<f64, Logical>, outputs: &[Rectangle<i32, Logical>]) -> bool {
        outputs
            .iter()
            .any(|geometry| geometry.to_f64().contains(pos))
    }

    #[test]
    fn confine_keeps_a_vertical_stack_reachable() {
        let outputs = [rect(0, 0, 1920, 1080), rect(0, 1080, 1920, 1080)];

        assert_eq!(
            confine_to_outputs((500.0, 2000.0).into(), outputs),
            (500.0, 2000.0).into()
        );
        let confined = confine_to_outputs((500.0, 5000.0).into(), outputs);
        assert_eq!(confined.x, 500.0);
        assert!(confined.y < 2160.0 && confined.y > 2159.0);
        assert!(on_some_output(confined, &outputs));
    }

    #[test]
    fn confine_respects_a_negative_origin() {
        let outputs = [rect(-1920, 0, 1920, 1080), rect(0, 0, 1920, 1080)];

        assert_eq!(
            confine_to_outputs((-5000.0, 100.0).into(), outputs),
            (-1920.0, 100.0).into()
        );
    }

    /// Regression for #218: the right and bottom edges are exclusive, so the
    /// pointer pushed against them must stay on the output instead of landing
    /// on `loc + size`, which is on no output.
    #[test]
    fn confine_keeps_right_and_bottom_edges_on_the_output() {
        let outputs = [rect(0, 0, 1920, 1080)];

        for pos in [
            (5000.0, 500.0),
            (500.0, 5000.0),
            (5000.0, 5000.0),
            (1920.0, 1080.0),
        ] {
            let confined = confine_to_outputs(pos.into(), outputs);
            assert!(
                on_some_output(confined, &outputs),
                "{pos:?} -> {confined:?}"
            );
        }
    }

    #[test]
    fn confine_keeps_the_pointer_out_of_layout_holes() {
        // A 1080p monitor next to a taller 1440p one leaves a hole below the
        // smaller monitor inside the bounding box.
        let outputs = [rect(0, 0, 1920, 1080), rect(1920, 0, 2560, 1440)];

        let confined = confine_to_outputs((500.0, 1300.0).into(), outputs);
        assert_eq!(confined.x, 500.0);
        assert!(confined.y < 1080.0 && confined.y > 1079.0);

        // Closer to the tall monitor than to the bottom of the small one.
        let confined = confine_to_outputs((1900.0, 1400.0).into(), outputs);
        assert_eq!(confined, (1920.0, 1400.0).into());
    }

    #[test]
    fn confine_leaves_positions_on_an_output_alone() {
        let outputs = [rect(0, 0, 1920, 1080), rect(1920, 0, 2560, 1440)];

        for pos in [
            (0.0, 0.0),
            (1919.5, 1079.5),
            (1920.0, 0.0),
            (4000.0, 1300.0),
        ] {
            assert_eq!(confine_to_outputs(pos.into(), outputs), pos.into());
        }
    }

    #[test]
    fn confine_without_outputs_is_a_no_op() {
        let outputs: [Rectangle<i32, Logical>; 0] = [];
        assert_eq!(
            confine_to_outputs((123.0, 456.0).into(), outputs),
            (123.0, 456.0).into()
        );
    }

    #[test]
    fn wheel_detents_prefer_the_v120_value() {
        // A regular 15 degree wheel sends 15 degrees / 120 v120 per detent.
        assert_eq!(wheel_detents(15.0, Some(120.0)), 1.0);
        // A 20 degree wheel turns 20 degrees per detent but is still 120 v120.
        assert_eq!(wheel_detents(20.0, Some(120.0)), 1.0);
        // A high-resolution wheel sends fractions of a detent.
        assert_eq!(wheel_detents(5.0, Some(40.0)), 40.0 / 120.0);
    }

    #[test]
    fn wheel_detents_fall_back_to_degrees() {
        assert_eq!(wheel_detents(15.0, None), 1.0);
        assert_eq!(wheel_detents(30.0, None), 2.0);
        // A stop event carries neither angle nor v120 movement.
        assert_eq!(wheel_detents(0.0, Some(0.0)), 0.0);
    }

    #[test]
    fn wheel_step_scales_with_the_factor_and_output_scale() {
        // Flutter divides the physical delta by the device pixel ratio, so
        // scaling here keeps the logical distance identical on every output.
        // 53 is the shipped step at factor 1.0; a factor scales it.
        assert_eq!(wheel_physical_pixels(1.0, 1.0, 1.0), 53.0);
        assert_eq!(wheel_physical_pixels(1.0, 1.0, 2.0) / 2.0, 53.0);
        assert_eq!(wheel_physical_pixels(1.0, 2.0, 1.0), 106.0);
    }

    #[test]
    fn scale_client_frame_scales_the_wheel_axis_and_v120() {
        let frame = AxisFrame::new(InputTime::from_micros(0))
            .source(AxisSource::Wheel)
            .value(Axis::Vertical, 15.0)
            .v120(Axis::Vertical, 120);

        let scaled = scale_client_frame(frame, 2.0, 1.0);

        assert_eq!(scaled.axis.1, 30.0);
        assert_eq!(scaled.v120, Some((0, 240)));
    }

    #[test]
    fn scale_client_frame_leaves_other_sources_alone() {
        let frame = AxisFrame::new(InputTime::from_micros(0))
            .source(AxisSource::Continuous)
            .value(Axis::Vertical, 15.0);

        let scaled = scale_client_frame(frame, 2.0, 3.0);

        assert_eq!(scaled.axis.1, 15.0);
    }

    #[test]
    fn scale_client_frame_scales_the_touchpad_by_its_own_factor() {
        let frame = AxisFrame::new(InputTime::from_micros(0))
            .source(AxisSource::Finger)
            .value(Axis::Vertical, 15.0)
            .stop(Axis::Horizontal);

        let scaled = scale_client_frame(frame, 2.0, 3.0);

        assert_eq!(scaled.axis.1, 45.0);
        assert_eq!(scaled.stop, (true, false));
    }
}
