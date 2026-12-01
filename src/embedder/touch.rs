//! Touchscreen input (see `docs/specifications/touch.md`).
//!
//! Every touch goes to Flutter, which hit-tests it. A touch that lands on a
//! client surface is claimed for it by the shell (`touch_down`); from then on
//! the compositor sends the client the rest of the touch itself, from the
//! device's events, so nothing else has to cross the platform channel.

use std::collections::{HashMap, VecDeque};
use std::time::Duration;

use smithay::backend::input::{InputTime, TouchSlot};
use smithay::input::touch::{DownEvent, MotionEvent, TouchDownGrab, TouchHandle, UpEvent};
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::wayland_server::protocol::wl_surface::WlSurface;
use smithay::reexports::wayland_server::Resource;
use smithay::utils::{Logical, Point, SERIAL_COUNTER};
use smithay::wayland::seat::WaylandFocus;
use tracing::{debug, warn};

use crate::backend::Backend;
use crate::capture;
use crate::flutter_engine::embedder::{
    FlutterPointerDeviceKind_kFlutterPointerDeviceKindTouch, FlutterPointerEvent,
    FlutterPointerPhase, FlutterPointerPhase_kAdd, FlutterPointerPhase_kCancel,
    FlutterPointerPhase_kDown, FlutterPointerPhase_kMove, FlutterPointerPhase_kRemove,
    FlutterPointerPhase_kUp, FlutterPointerSignalKind_kFlutterPointerSignalKindNone,
};
use crate::flutter_engine::wayland_messages::{
    GestureSwipeBeginEventMessage, GestureSwipeEndEventMessage, GestureSwipeUpdateEventMessage,
};
use crate::flutter_engine::FlutterEngine;
use crate::focus::PointerFocusTarget;
use crate::state::State;
use crate::touch_swipe::{SwipeEvent, SwipeRecognizer};

/// The button the screenshot selection reads a touch as.
const BTN_LEFT: u32 = 0x110;

/// The first Flutter device id of a touch. Pointer devices use their 16-bit
/// USB product id, so the two never meet.
const FIRST_TOUCH_ID: i32 = 1 << 20;

/// How many touches that ended before the shell claimed them are remembered.
/// The shell never tells that a touch was its own, so they cannot be kept
/// until an answer.
const MAX_ENDED: usize = 16;

/// How close to the top or bottom edge a touch starts when the finger came
/// from outside the screen (logical pixels).
const EDGE: f64 = 16.0;

/// How far an edge touch goes before it is known for a swipe in or not.
const EDGE_SLOP: f64 = 24.0;

/// How far a swipe in from an edge goes to leave gaming mode.
const EDGE_TRAVEL: f64 = 100.0;

/// How long an edge touch that does not move is kept from the game.
const EDGE_HOLD: Duration = Duration::from_millis(250);

/// How long a whole hand that does not swipe is kept from a client.
const HAND_HOLD: Duration = Duration::from_millis(700);

/// A surface and its origin in global compositor space.
type Focus = (PointerFocusTarget, Point<f64, Logical>);

#[derive(Debug, Clone, Copy, PartialEq)]
enum Edge {
    Top,
    Bottom,
}

/// What an edge touch turns out to be.
#[derive(Debug, PartialEq)]
enum EdgeTouch {
    Unknown,
    /// A touch of the game.
    Game,
    SwipeIn,
    /// A swipe in that went far enough.
    Leave,
}

/// The edge of an output of this height a touch at `y` starts from, if any.
fn edge_at(y: f64, height: f64) -> Option<Edge> {
    if y < EDGE {
        Some(Edge::Top)
    } else if y >= height - EDGE {
        Some(Edge::Bottom)
    } else {
        None
    }
}

/// What a touch is that started at `edge` and went this far. `swiping` when it
/// was known for a swipe in already.
fn edge_touch(edge: Edge, travel: Point<f64, Logical>, swiping: bool) -> EdgeTouch {
    let inward = match edge {
        Edge::Top => travel.y,
        Edge::Bottom => -travel.y,
    };
    let vertical = inward > travel.x.abs();
    if swiping || (vertical && inward >= EDGE_SLOP) {
        if inward >= EDGE_TRAVEL {
            EdgeTouch::Leave
        } else {
            EdgeTouch::SwipeIn
        }
    } else if travel.x.hypot(travel.y) >= EDGE_SLOP {
        EdgeTouch::Game
    } else {
        EdgeTouch::Unknown
    }
}

/// What a client's touches are relative to.
#[derive(Debug, Clone)]
struct Target {
    /// The surface, where it was when the touch was given to it.
    focus: Focus,
    /// Its id, when the compositor may place it: it can then move under the
    /// touch (see [`State::moved_touch_location`]).
    surface_id: Option<u64>,
}

/// What a client is sent of its touches.
#[derive(Debug)]
enum ClientEvent {
    Down(Focus, DownEvent),
    Motion(Focus, MotionEvent),
    Up(TouchSlot, InputTime),
    Frame,
}

/// Client events kept back while the fingers may be making a swipe, which
/// clients must see nothing of: they would scroll or zoom with it.
#[derive(Debug)]
struct Hold {
    events: Vec<ClientEvent>,
    /// How many fingers it waits with.
    fingers: usize,
    /// Tells a hold from the next ones, for its timer.
    generation: u64,
}

/// Who a touch belongs to.
#[derive(Debug)]
enum Owner {
    /// Flutter: a shell widget, or a surface the shell has not claimed yet.
    Shell,
    /// A client, as this `wl_touch` id.
    Client { slot: TouchSlot, target: Target },
    /// The screenshot selection.
    Capture,
    /// An edge of a game's output: a swipe in from it leaves the game. Until
    /// it is known for one, it may still be a touch of the game.
    Edge { edge: Edge, swiping: bool },
    /// Nobody any more (a cancelled touch), until it is lifted.
    Nobody,
}

/// One finger, from its down to its up.
#[derive(Debug)]
struct TouchPoint {
    owner: Owner,
    /// The view the touch started in, when Flutter receives it. It stays in
    /// that view, as a mouse drag does.
    view_id: Option<i64>,
    /// Where and when it started: what a client gets when it is claimed.
    start: Point<f64, Logical>,
    started: InputTime,
    location: Point<f64, Logical>,
    moved: InputTime,
    ended: Option<InputTime>,
}

/// The touches in progress.
#[derive(Debug)]
struct TouchPoints {
    points: HashMap<i32, TouchPoint>,
    /// The touch each device slot is currently at.
    active: HashMap<(String, TouchSlot), i32>,
    /// Touches of the shell that ended, oldest first.
    ended: VecDeque<i32>,
    next_id: i32,
}

impl Default for TouchPoints {
    fn default() -> Self {
        TouchPoints {
            points: HashMap::new(),
            active: HashMap::new(),
            ended: VecDeque::new(),
            next_id: FIRST_TOUCH_ID,
        }
    }
}

impl TouchPoints {
    /// Starts a touch. Ids are not reused while anything may refer to them, so
    /// a late claim cannot reach the next touch of the same slot.
    fn begin(
        &mut self,
        device: &str,
        slot: TouchSlot,
        view_id: Option<i64>,
        location: Point<f64, Logical>,
        time: InputTime,
    ) -> i32 {
        let id = self.next_id;
        self.next_id = self.next_id.checked_add(1).unwrap_or(FIRST_TOUCH_ID);
        self.active.insert((device.to_owned(), slot), id);
        self.points.insert(
            id,
            TouchPoint {
                owner: Owner::Shell,
                view_id,
                start: location,
                started: time,
                location,
                moved: time,
                ended: None,
            },
        );
        id
    }

    fn id(&self, device: &str, slot: TouchSlot) -> Option<i32> {
        self.active.get(&(device.to_owned(), slot)).copied()
    }

    /// Ends a touch: its slot is free again. A touch nobody claimed is kept a
    /// while, as a quick tap ends before the shell claims it.
    fn end(&mut self, device: &str, slot: TouchSlot, time: InputTime) {
        let Some(id) = self.active.remove(&(device.to_owned(), slot)) else {
            return;
        };
        let Some(point) = self.points.get_mut(&id) else {
            return;
        };
        if !matches!(point.owner, Owner::Shell) || point.view_id.is_none() {
            self.points.remove(&id);
            return;
        }
        point.ended = Some(time);
        self.ended.push_back(id);
        while self.ended.len() > MAX_ENDED {
            if let Some(id) = self.ended.pop_front() {
                self.points.remove(&id);
            }
        }
    }

    /// Forgets a touch altogether.
    fn forget(&mut self, device: &str, slot: TouchSlot) {
        if let Some(id) = self.active.remove(&(device.to_owned(), slot)) {
            self.points.remove(&id);
        }
    }

    fn remove(&mut self, id: i32) {
        self.points.remove(&id);
        self.ended.retain(|ended| *ended != id);
    }

    fn is_active(&self, id: i32) -> bool {
        self.points
            .get(&id)
            .is_some_and(|point| point.ended.is_none())
    }

    /// The lowest `wl_touch` id no client touch holds. Device slots cannot be
    /// used: two touchscreens share them.
    fn free_client_slot(&self) -> TouchSlot {
        let slot = (0u32..)
            .map(|slot| TouchSlot::from(Some(slot)))
            .find(|slot| {
                !self.points.values().any(|point| {
                    matches!(&point.owner, Owner::Client { slot: used, .. } if used == slot)
                })
            });
        slot.unwrap_or_default()
    }

    /// The touches clients hold.
    fn client_points(&self) -> Vec<(i32, TouchSlot, Point<f64, Logical>, Target)> {
        self.points
            .iter()
            .filter_map(|(id, point)| match &point.owner {
                Owner::Client { slot, target } => {
                    Some((*id, *slot, point.location, target.clone()))
                }
                _ => None,
            })
            .collect()
    }
}

#[derive(Debug, Default)]
pub struct TouchState {
    points: TouchPoints,
    /// Whether the last input was a touch rather than the pointer: the pointer
    /// is then hidden, and not where a press happened.
    in_use: bool,
    /// The latest touch.
    latest: Option<i32>,
    /// The touch that started the floating move or resize in progress; `None`
    /// when the pointer did.
    gesture: Option<i32>,
    /// Client touches lifted during a drag and drop, whose grab keeps the up
    /// to itself: the client still has to learn of them.
    swallowed_ups: Vec<(TouchSlot, InputTime)>,
    /// The surface the latest touch was claimed for.
    touched_surface: Option<u64>,
    /// Whether the touches make a shell gesture.
    swipe: SwipeRecognizer,
    hold: Option<Hold>,
    /// Where clients last saw each of their touches.
    sent: HashMap<TouchSlot, Point<f64, Logical>>,
    hold_generation: u64,
    /// Client events wait for the end of their frame.
    frame_pending: bool,
}

impl<BackendData: Backend + 'static> State<BackendData> {
    /// Advertises the touch capability. Done when a touchscreen shows up, as
    /// clients change their interface for it.
    pub(crate) fn add_touch(&mut self) -> TouchHandle<Self> {
        match self.seat.get_touch() {
            Some(touch) => touch,
            None => self.seat.add_touch(),
        }
    }

    /// Withdraws the touch capability, once no touchscreen is left.
    pub(crate) fn remove_touch(&mut self) {
        if self.seat.get_touch().is_none() {
            return;
        }
        self.cancel_client_touches();
        self.seat.remove_touch();
    }

    /// The pointer is the input in use again: it shows, and presses are its.
    pub(crate) fn on_pointer_in_use(&mut self) {
        if !self.touch.in_use {
            return;
        }
        self.touch.in_use = false;
        self.touch.touched_surface = None;
        self.cursor_state.lock().unwrap().set_hidden(false);
        self.request_render();
    }

    /// Starts an interactive move or resize from the press in progress: the
    /// location it starts from, and from then on only that press drives it.
    ///
    /// The press is the touch the requesting client holds when it names its
    /// `surface`, else the pointer's pressed button, else the latest touch.
    /// `None` when that touch already ended, and nothing would end the gesture.
    pub(crate) fn begin_press_gesture(
        &mut self,
        surface: Option<&WlSurface>,
    ) -> Option<Point<f64, Logical>> {
        let client = surface.and_then(|surface| surface.client());
        let held = client.and_then(|client| {
            self.touch
                .points
                .client_points()
                .into_iter()
                .filter(|(_, _, _, target)| {
                    target
                        .focus
                        .0
                        .wl_surface()
                        .and_then(|surface| surface.client())
                        .is_some_and(|holder| holder.id() == client.id())
                })
                .map(|(id, ..)| id)
                .max()
        });
        let pointer_pressed = self
            .flutter_engine()
            .mouse_button_tracker
            .are_any_buttons_pressed();
        if held.is_none() && (pointer_pressed || !self.touch.in_use) {
            self.touch.gesture = None;
            return Some(self.pointer.current_location());
        }
        let id = held.or(self.touch.latest)?;
        if !self.touch.points.is_active(id) {
            return None;
        }
        self.touch.gesture = Some(id);
        self.touch
            .points
            .points
            .get(&id)
            .map(|point| point.location)
    }

    /// The client surface under the press: the pointer's, or the latest
    /// touch's when that is the input in use.
    pub(crate) fn press_target(&self) -> Option<PointerFocusTarget> {
        if !self.touch.in_use {
            return self
                .pointer_focus
                .as_ref()
                .map(|(target, _)| target.clone());
        }
        let surface = self.surfaces.get(&self.touch.touched_surface?)?;
        Some(PointerFocusTarget::from(surface))
    }

    /// Whether a touch drives the floating move or resize in progress.
    pub(crate) fn touch_drives_floating_gesture(&self) -> bool {
        (self.floating_move.is_some() || self.floating_resize.is_some())
            && self
                .touch
                .gesture
                .is_some_and(|id| self.touch.points.is_active(id))
    }

    /// A finger touched the screen at `location`, in global compositor space.
    pub(crate) fn on_touch_down(
        &mut self,
        device: &str,
        slot: TouchSlot,
        location: Point<f64, Logical>,
        time: InputTime,
    ) {
        self.request_render();
        let location = self.mirrored_location(location);
        let Some(view_id) = self.view_id_at(location) else {
            debug!("dropping touch: it is not over a mapped output");
            return;
        };
        self.add_touch();
        self.touch.in_use = true;
        self.touch.touched_surface = None;
        self.cursor_state.lock().unwrap().set_hidden(true);

        if self.touch.points.id(device, slot).is_some() {
            debug!(?slot, "touch down in a slot that is already down");
            self.on_touch_cancel(device, slot);
        }

        if self.capture_state.session.is_some() {
            let id = self.touch.points.begin(device, slot, None, location, time);
            // The selection is one drag: other fingers do nothing.
            let dragging = self
                .touch
                .points
                .points
                .values()
                .any(|point| matches!(point.owner, Owner::Capture));
            self.set_owner(
                id,
                if dragging {
                    Owner::Nobody
                } else {
                    Owner::Capture
                },
            );
            if !dragging {
                capture::capture_pointer_motion_to(self, location);
                capture::capture_pointer_press(self, BTN_LEFT);
            }
            return;
        }

        // A game has the touches of its output, without the shell in between.
        let in_game = self.gaming_input_active()
            && self
                .gaming_output_bounds()
                .is_none_or(|bounds| bounds.to_f64().contains(location));
        if in_game {
            let id = self.touch.points.begin(device, slot, None, location, time);
            self.touch.latest = Some(id);
            let edge = self.geometry_for_view(view_id).and_then(|geometry| {
                edge_at(
                    location.y - f64::from(geometry.loc.y),
                    f64::from(geometry.size.h),
                )
            });
            match edge {
                Some(edge) => {
                    self.set_owner(
                        id,
                        Owner::Edge {
                            edge,
                            swiping: false,
                        },
                    );
                    self.release_still_edge_touch(id);
                }
                None => self.give_touch_to_game(id),
            }
            return;
        }

        // Like a click, and before the touch reaches Flutter, so it lands in a
        // view that already owns the keyboard.
        self.flutter_engine_mut().set_focused_view(Some(view_id));
        let id = self
            .touch
            .points
            .begin(device, slot, Some(view_id), location, time);
        self.touch.latest = Some(id);
        if self.swipe_down(id, view_id, location, time) {
            // The hand is swiping, or was: the finger is not a touch.
            self.take_touch(id);
            return;
        }
        self.send_touch(id, FlutterPointerPhase_kAdd);
        self.send_touch(id, FlutterPointerPhase_kDown);
    }

    pub(crate) fn on_touch_motion(
        &mut self,
        device: &str,
        slot: TouchSlot,
        location: Point<f64, Logical>,
        time: InputTime,
    ) {
        self.request_render();
        let Some(id) = self.touch.points.id(device, slot) else {
            return;
        };
        let location = self.mirrored_location(location);
        let Some(point) = self.touch.points.points.get_mut(&id) else {
            return;
        };
        point.location = location;
        point.moved = time;

        if matches!(point.owner, Owner::Capture) {
            capture::capture_pointer_motion_to(self, location);
            return;
        }
        if self.edge_motion(id, location) {
            return;
        }
        if self.swipe_motion(id, location, time) {
            return;
        }
        self.send_touch(id, FlutterPointerPhase_kMove);

        // The compositor owns a floating gesture: the client must not see it.
        if self.touch.gesture == Some(id) && self.touch_drives_floating_gesture() {
            if self.floating_move.is_some() {
                self.update_floating_move(location);
            } else {
                self.update_floating_resize(location);
            }
            return;
        }
        self.send_client_motion(id);
    }

    pub(crate) fn on_touch_up(&mut self, device: &str, slot: TouchSlot, time: InputTime) {
        self.request_render();
        let Some(id) = self.touch.points.id(device, slot) else {
            return;
        };
        let ended = self.touch.swipe.up(id, false);
        self.on_swipe_event(ended, time);
        self.update_hold();
        self.send_touch(id, FlutterPointerPhase_kUp);
        self.send_touch(id, FlutterPointerPhase_kRemove);
        self.end_touch_gesture(id);
        if self.is_undecided_edge_touch(id) {
            // A tap on the edge.
            self.give_touch_to_game(id);
        }

        let client_slot = match self.touch.points.points.get(&id).map(|point| &point.owner) {
            Some(Owner::Client { slot, .. }) => Some(*slot),
            Some(Owner::Capture) => {
                capture::capture_pointer_release(self, BTN_LEFT);
                None
            }
            _ => None,
        };
        self.touch.points.end(device, slot, time);
        if let Some(slot) = client_slot {
            self.send_client_event(ClientEvent::Up(slot, time));
        }
    }

    /// Sends the ups a drag and drop kept to itself, once it is over. Without
    /// them the client believes the finger is still down.
    fn send_swallowed_ups(&mut self) {
        let Some(touch) = self.seat.get_touch() else {
            self.touch.swallowed_ups.clear();
            return;
        };
        if touch.is_grabbed() {
            return;
        }
        for (slot, time) in std::mem::take(&mut self.touch.swallowed_ups) {
            touch.up(self, &up_event(slot, time));
            self.touch.frame_pending = true;
        }
    }

    /// The device took a touch back (a palm, a suspended device).
    pub(crate) fn on_touch_cancel(&mut self, device: &str, slot: TouchSlot) {
        self.request_render();
        let Some(id) = self.touch.points.id(device, slot) else {
            return;
        };
        let ended = self.touch.swipe.up(id, true);
        self.on_swipe_event(ended, InputTime::now());
        self.update_hold();
        self.send_touch(id, FlutterPointerPhase_kCancel);
        self.send_touch(id, FlutterPointerPhase_kRemove);
        self.end_touch_gesture(id);
        match self.touch.points.points.get(&id).map(|point| &point.owner) {
            Some(Owner::Client { .. }) => self.cancel_client_touches(),
            Some(Owner::Capture) => capture::cancel_capture_session(self),
            _ => {}
        }
        self.touch.points.forget(device, slot);
    }

    /// Adds a finger to the swipe recognizer. Returns whether a swipe already
    /// has the hand.
    fn swipe_down(
        &mut self,
        id: i32,
        view_id: i64,
        location: Point<f64, Logical>,
        time: InputTime,
    ) -> bool {
        let swiping = self.touch.swipe.is_swiping();
        let ended = self.touch.swipe.down(id, view_id, location);
        self.on_swipe_event(ended, time);
        self.update_hold();
        swiping
    }

    /// Follows a finger for the swipe. Returns whether a swipe has it.
    fn swipe_motion(&mut self, id: i32, location: Point<f64, Logical>, time: InputTime) -> bool {
        let event = self.touch.swipe.motion(id, location);
        if matches!(event, Some(SwipeEvent::Begin { .. })) && !self.swipe_allowed() {
            self.touch.swipe.reject();
            self.update_hold();
            return false;
        }
        let taken = event.is_some();
        self.on_swipe_event(event, time);
        self.update_hold();
        taken
    }

    /// Starts or ends keeping client events back, as the fingers may or may
    /// not be making a swipe.
    fn update_hold(&mut self) {
        let fingers = self
            .touch
            .swipe
            .undecided()
            .filter(|_| self.swipe_allowed());
        let Some(fingers) = fingers else {
            self.release_hold();
            return;
        };
        if self
            .touch
            .hold
            .as_ref()
            .is_some_and(|hold| hold.fingers == fingers)
        {
            return;
        }
        self.touch.hold_generation += 1;
        let generation = self.touch.hold_generation;
        let hold = self.touch.hold.get_or_insert_with(|| Hold {
            events: Vec::new(),
            fingers,
            generation,
        });
        hold.fingers = fingers;
        hold.generation = generation;
        let timer = self.loop_handle.insert_source(
            Timer::from_duration(HAND_HOLD),
            move |_, _, state: &mut State<BackendData>| {
                let current = state
                    .touch
                    .hold
                    .as_ref()
                    .is_some_and(|hold| hold.generation == generation);
                if current {
                    // The client has the hand now: it is not taken back.
                    state.touch.swipe.reject();
                    state.release_hold();
                }
                TimeoutAction::Drop
            },
        );
        if let Err(error) = timer {
            warn!("cannot time held touches: {error}");
            self.release_hold();
        }
    }

    /// Sends the client events kept back, in their order.
    fn release_hold(&mut self) {
        let Some(hold) = self.touch.hold.take() else {
            return;
        };
        for event in hold.events {
            self.send_client_event(event);
        }
    }

    /// Sends a client event, or keeps it back with the others.
    fn send_client_event(&mut self, event: ClientEvent) {
        if let Some(hold) = self.touch.hold.as_mut() {
            hold.events.push(event);
            return;
        }
        let Some(touch) = self.seat.get_touch() else {
            return;
        };
        match event {
            ClientEvent::Down(focus, mut event) => {
                // Serials follow the order things are sent in.
                event.serial = SERIAL_COUNTER.next_serial();
                self.send_swallowed_ups();
                self.touch.sent.insert(event.slot, event.location);
                touch.down(self, Some(focus), &event);
                self.touch.frame_pending = true;
            }
            ClientEvent::Motion(focus, event) => {
                self.touch.sent.insert(event.slot, event.location);
                touch.motion(self, Some(focus), &event);
                self.touch.frame_pending = true;
            }
            ClientEvent::Up(slot, time) => {
                self.touch.sent.remove(&slot);
                let implicit = touch
                    .with_grab(|_, grab| grab.downcast_ref::<TouchDownGrab<Self>>().is_some())
                    .unwrap_or(true);
                touch.up(self, &up_event(slot, time));
                if !implicit {
                    self.touch.swallowed_ups.push((slot, time));
                }
                self.touch.frame_pending = true;
                self.send_swallowed_ups();
            }
            ClientEvent::Frame => self.send_pending_frame(),
        }
    }

    /// Whether a swipe may take the touches: nothing else is being done with
    /// them, or with the touchpad.
    fn swipe_allowed(&self) -> bool {
        let dragging = self.seat.get_touch().is_some_and(|touch| {
            touch
                .with_grab(|_, grab| grab.downcast_ref::<TouchDownGrab<Self>>().is_none())
                .unwrap_or(false)
        });
        self.shell_gestures_allowed()
            && self.shell_swipe_fingers.is_none()
            && !self.touch_drives_floating_gesture()
            && !dragging
    }

    fn on_swipe_event(&mut self, event: Option<SwipeEvent>, time: InputTime) {
        match event {
            None => {}
            Some(SwipeEvent::Begin { fingers, delta }) => {
                for id in self.touch.swipe.ids() {
                    self.send_touch(id, FlutterPointerPhase_kCancel);
                    self.send_touch(id, FlutterPointerPhase_kRemove);
                }
                self.cancel_client_touches();
                for id in self.touch.swipe.ids() {
                    self.take_touch(id);
                }
                self.touch.touched_surface = None;
                let fingers = fingers as u32;
                self.shell_swipe_fingers = Some(fingers);
                // As with a touchpad's natural scrolling: the content goes
                // with the fingers.
                self.send_swipe(
                    "gesture_swipe_begin",
                    serde_json::json!(GestureSwipeBeginEventMessage {
                        time: time.millis(),
                        fingers,
                        natural_scroll: true,
                        direct: true,
                    }),
                );
                self.send_swipe_update(delta, time);
            }
            Some(SwipeEvent::Update { delta }) => self.send_swipe_update(delta, time),
            Some(SwipeEvent::End { cancelled }) => {
                let Some(fingers) = self.shell_swipe_fingers.take() else {
                    return;
                };
                let cancelled = cancelled || !self.shell_gestures_allowed();
                self.send_swipe(
                    "gesture_swipe_end",
                    serde_json::json!(GestureSwipeEndEventMessage {
                        time: time.millis(),
                        fingers,
                        cancelled,
                    }),
                );
            }
        }
    }

    fn send_swipe_update(&mut self, delta: Point<f64, Logical>, time: InputTime) {
        let Some(fingers) = self.shell_swipe_fingers else {
            return;
        };
        if !self.shell_gestures_allowed() {
            self.cancel_shell_swipe(time.millis());
            return;
        }
        self.send_swipe(
            "gesture_swipe_update",
            serde_json::json!(GestureSwipeUpdateEventMessage {
                time: time.millis(),
                fingers,
                delta_x: -delta.x,
                delta_y: -delta.y,
            }),
        );
    }

    fn send_swipe(&mut self, method: &str, message: serde_json::Value) {
        self.flutter_engine_mut()
            .platform_method_channel
            .invoke_method(method, Some(Box::new(message)), None);
    }

    fn give_touch_to_game(&mut self, id: i32) {
        match self
            .gaming_pointer_focus()
            .filter(|_| self.gaming_input_active())
        {
            Some(focus) => self.give_touch_to_client(id, focus, None),
            None => self.set_owner(id, Owner::Nobody),
        }
    }

    fn is_undecided_edge_touch(&self, id: i32) -> bool {
        self.touch
            .points
            .points
            .get(&id)
            .is_some_and(|point| matches!(point.owner, Owner::Edge { swiping: false, .. }))
    }

    /// Gives an edge touch that stays where it is to the game, soon enough for
    /// a button held there.
    fn release_still_edge_touch(&mut self, id: i32) {
        let timer = self.loop_handle.insert_source(
            Timer::from_duration(EDGE_HOLD),
            move |_, _, state: &mut State<BackendData>| {
                if state.is_undecided_edge_touch(id) {
                    state.give_touch_to_game(id);
                }
                TimeoutAction::Drop
            },
        );
        if let Err(error) = timer {
            warn!("cannot time an edge touch: {error}");
            self.give_touch_to_game(id);
        }
    }

    /// Follows a touch that started at an edge of a game's output. Returns
    /// whether it is still one.
    fn edge_motion(&mut self, id: i32, location: Point<f64, Logical>) -> bool {
        let Some(point) = self.touch.points.points.get_mut(&id) else {
            return false;
        };
        let Owner::Edge { edge, swiping } = point.owner else {
            return false;
        };
        match edge_touch(edge, location - point.start, swiping) {
            EdgeTouch::Unknown => {}
            EdgeTouch::SwipeIn => {
                point.owner = Owner::Edge {
                    edge,
                    swiping: true,
                }
            }
            EdgeTouch::Game => self.give_touch_to_game(id),
            EdgeTouch::Leave => {
                point.owner = Owner::Nobody;
                self.cancel_client_touches();
                crate::keyboard::leave_gaming_mode(self);
            }
        }
        true
    }

    /// Takes a touch from whoever had it, until it is lifted.
    fn take_touch(&mut self, id: i32) {
        if let Some(point) = self.touch.points.points.get_mut(&id) {
            point.owner = Owner::Nobody;
            point.view_id = None;
        }
    }

    /// The end of a set of events that belong together.
    pub(crate) fn on_touch_frame(&mut self) {
        let framed = match &self.touch.hold {
            // Nothing held waits for a frame; what was sent before may.
            Some(hold) => matches!(hold.events.last(), None | Some(ClientEvent::Frame)),
            None => false,
        };
        if framed {
            self.send_pending_frame();
        } else {
            self.send_client_event(ClientEvent::Frame);
        }
    }

    fn send_pending_frame(&mut self) {
        if !std::mem::take(&mut self.touch.frame_pending) {
            return;
        }
        if let Some(touch) = self.seat.get_touch() {
            touch.frame(self);
        }
    }

    /// Cancels every touch clients hold: a `wl_touch` cancel has no id.
    pub(crate) fn cancel_client_touches(&mut self) {
        self.touch.hold = None;
        let points = self.touch.points.client_points();
        let Some(touch) = self.seat.get_touch() else {
            return;
        };
        if points.is_empty() {
            return;
        }
        // Smithay only cancels the touches something happened to since the
        // last frame: they stay where the client saw them last, or it would
        // follow them there before the cancel.
        let sent = std::mem::take(&mut self.touch.sent);
        for (id, slot, location, target) in points {
            touch.motion(
                self,
                Some(target.focus),
                &MotionEvent {
                    slot,
                    location: sent.get(&slot).copied().unwrap_or(location),
                    time: InputTime::now(),
                },
            );
            self.set_owner(id, Owner::Nobody);
        }
        touch.cancel(self);
        self.touch.frame_pending = false;
    }

    /// The shell hit-tested touch `id` on a surface whose origin it drew at
    /// `origin`: the surface's client gets the touch, from its start.
    pub(crate) fn claim_touch(&mut self, id: i32, surface_id: u64, origin: Point<f64, Logical>) {
        // A locked session sends clients nothing.
        if self.is_locked() {
            return;
        }
        if !self
            .touch
            .points
            .points
            .get(&id)
            .is_some_and(|point| matches!(point.owner, Owner::Shell))
        {
            debug!(id, surface_id, "ignoring the claim of an unknown touch");
            return;
        }
        let Some(surface) = self.surfaces.get(&surface_id).cloned() else {
            return;
        };
        if let Some(x11_surface) = self.x11_surface_per_wl_surface.get(&surface).cloned() {
            if let Some(xwm) = self
                .xwayland_state
                .as_mut()
                .and_then(|xwayland| xwayland.xwm.as_mut())
            {
                let _ = xwm.raise_window(&x11_surface);
            }
        }
        if self.touch.latest == Some(id) {
            self.touch.touched_surface = Some(surface_id);
        }
        let origin = self.native_surface_origin(surface_id).unwrap_or(origin);
        self.give_touch_to_client(
            id,
            (PointerFocusTarget::from(&surface), origin),
            Some(surface_id),
        );
    }

    /// The origin of a surface the compositor places itself, which what the
    /// shell drew last can lag (see `pointer_focus`).
    fn native_surface_origin(&self, surface_id: u64) -> Option<Point<f64, Logical>> {
        let windows = &self.meta_window_state;
        if let Some(popup) = windows
            .meta_popup_id_per_surface_id
            .get(&surface_id)
            .and_then(|id| windows.meta_popups.get(id))
        {
            return windows.popup_surface_origin(popup);
        }
        let window = windows
            .meta_window_id_per_surface_id
            .get(&surface_id)
            .and_then(|id| windows.meta_windows.get(id))?;
        window
            .is_floating()
            .then(|| window.surface_origin())
            .flatten()
    }

    /// Sends a client touch `id` as far as it went, and the rest of it as it
    /// comes.
    fn give_touch_to_client(&mut self, id: i32, focus: Focus, surface_id: Option<u64>) {
        // While a client holds a touch, its surface has the others too.
        let target = self
            .touch
            .points
            .client_points()
            .into_iter()
            .map(|(_, _, _, target)| target)
            .next()
            .unwrap_or(Target { focus, surface_id });
        let focus = target.focus.clone();
        let slot = self.touch.points.free_client_slot();
        let Some(point) = self.touch.points.points.get_mut(&id) else {
            return;
        };
        point.owner = Owner::Client { slot, target };
        let (start, started) = (point.start, point.started);
        let (location, moved, ended) = (point.location, point.moved, point.ended);
        self.send_client_event(ClientEvent::Down(
            focus,
            DownEvent {
                slot,
                location: start,
                serial: SERIAL_COUNTER.next_serial(),
                time: started,
            },
        ));
        self.on_touch_frame();
        if location != start && !self.touch_drives_floating_gesture() {
            self.send_client_motion_at(id, moved);
            self.on_touch_frame();
        }
        if let Some(time) = ended {
            self.touch.points.remove(id);
            self.send_client_event(ClientEvent::Up(slot, time));
        }
        self.on_touch_frame();
    }

    fn send_client_motion(&mut self, id: i32) {
        if let Some(moved) = self.touch.points.points.get(&id).map(|point| point.moved) {
            self.send_client_motion_at(id, moved);
        }
    }

    fn send_client_motion_at(&mut self, id: i32, time: InputTime) {
        if self.is_locked() {
            return;
        }
        let Some(point) = self.touch.points.points.get(&id) else {
            return;
        };
        let Owner::Client { slot, target } = &point.owner else {
            return;
        };
        let event = MotionEvent {
            slot: *slot,
            location: self.moved_touch_location(point.location, target),
            time,
        };
        // The focus is where a drag and drop the client started drops: its own
        // surface, the only one known to be under the touch.
        let focus = target.focus.clone();
        self.send_client_event(ClientEvent::Motion(focus, event));
    }

    /// Where a touch is for a surface that may have moved since it was given
    /// the touch. Smithay keeps the origin of the down; a window that moves
    /// itself from the touch would see its own movement again, and accelerate.
    fn moved_touch_location(
        &self,
        location: Point<f64, Logical>,
        target: &Target,
    ) -> Point<f64, Logical> {
        let origin = target
            .surface_id
            .and_then(|surface_id| self.native_surface_origin(surface_id))
            .unwrap_or(target.focus.1);
        location - (origin - target.focus.1)
    }

    /// Cancels the touches in view `view_id`, which is going away: their end
    /// could not be sent any more.
    pub(crate) fn cancel_touches_in_view(&mut self, view_id: i64) {
        let touches: Vec<(String, TouchSlot)> = self
            .touch
            .points
            .active
            .iter()
            .filter(|(_, id)| {
                self.touch
                    .points
                    .points
                    .get(id)
                    .is_some_and(|point| point.view_id == Some(view_id))
            })
            .map(|(key, _)| key.clone())
            .collect();
        for (device, slot) in touches {
            self.on_touch_cancel(&device, slot);
        }
    }

    fn set_owner(&mut self, id: i32, owner: Owner) {
        if let Some(point) = self.touch.points.points.get_mut(&id) {
            point.owner = owner;
        }
    }

    fn end_touch_gesture(&mut self, id: i32) {
        if self.touch.gesture == Some(id) && self.touch_drives_floating_gesture() {
            self.end_floating_move();
            self.end_floating_resize();
        }
        if self.touch.gesture == Some(id) {
            self.touch.gesture = None;
        }
    }

    /// Sends Flutter an event of touch `id`, where it is, if the touch is one
    /// Flutter receives.
    fn send_touch(&mut self, id: i32, phase: FlutterPointerPhase) {
        let Some(point) = self.touch.points.points.get(&id) else {
            return;
        };
        let Some(view_id) = point.view_id else {
            return;
        };
        let (Some(scale), Some(geometry)) = (
            self.scale_for_view(view_id),
            self.geometry_for_view(view_id),
        ) else {
            debug!(view_id, "dropping touch: no output owns view");
            return;
        };
        let location = point.location - geometry.loc.to_f64();
        let result = self
            .flutter_engine()
            .send_pointer_event(FlutterPointerEvent {
                struct_size: size_of::<FlutterPointerEvent>(),
                phase,
                timestamp: FlutterEngine::<BackendData>::current_time_us() as usize,
                x: location.x * scale,
                y: location.y * scale,
                device: id,
                signal_kind: FlutterPointerSignalKind_kFlutterPointerSignalKindNone,
                scroll_delta_x: 0.0,
                scroll_delta_y: 0.0,
                device_kind: FlutterPointerDeviceKind_kFlutterPointerDeviceKindTouch,
                buttons: 0,
                pan_x: 0.0,
                pan_y: 0.0,
                scale: 1.0,
                rotation: 0.0,
                view_id,
                pressure: 0.0,
                pressure_min: 0.0,
                pressure_max: 0.0,
            });
        if let Err(error) = result {
            warn!("{error}");
        }
    }
}

fn up_event(slot: TouchSlot, time: InputTime) -> UpEvent {
    UpEvent {
        slot,
        serial: SERIAL_COUNTER.next_serial(),
        time,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn touches_start_from_the_top_and_bottom_edges() {
        assert_eq!(edge_at(0.0, 800.0), Some(Edge::Top));
        assert_eq!(edge_at(15.9, 800.0), Some(Edge::Top));
        assert_eq!(edge_at(16.0, 800.0), None);
        assert_eq!(edge_at(783.9, 800.0), None);
        assert_eq!(edge_at(799.9, 800.0), Some(Edge::Bottom));
    }

    #[test]
    fn a_swipe_in_from_an_edge_leaves_the_game() {
        let touch = |edge, x: f64, y: f64, swiping| edge_touch(edge, (x, y).into(), swiping);
        assert_eq!(touch(Edge::Top, 2.0, 10.0, false), EdgeTouch::Unknown);
        assert_eq!(touch(Edge::Top, 5.0, 30.0, false), EdgeTouch::SwipeIn);
        assert_eq!(touch(Edge::Top, 5.0, 100.0, true), EdgeTouch::Leave);
        assert_eq!(touch(Edge::Bottom, 5.0, -30.0, false), EdgeTouch::SwipeIn);
        // A fast one.
        assert_eq!(touch(Edge::Bottom, 5.0, -140.0, false), EdgeTouch::Leave);
        // Along the edge, or mostly so.
        assert_eq!(touch(Edge::Top, 30.0, 0.0, false), EdgeTouch::Game);
        assert_eq!(touch(Edge::Bottom, 30.0, -25.0, false), EdgeTouch::Game);
        // Known for a swipe: it stays one, back and forth.
        assert_eq!(touch(Edge::Top, 40.0, 10.0, true), EdgeTouch::SwipeIn);
    }

    fn slot(id: u32) -> TouchSlot {
        TouchSlot::from(Some(id))
    }

    fn begin(points: &mut TouchPoints, device: &str, id: u32) -> i32 {
        points.begin(
            device,
            slot(id),
            Some(0),
            (1.0, 2.0).into(),
            InputTime::from_micros(1),
        )
    }

    #[test]
    fn touchscreens_do_not_share_slots() {
        let mut points = TouchPoints::default();
        let first = begin(&mut points, "a", 0);
        let second = begin(&mut points, "b", 0);
        assert_ne!(first, second);
        assert_eq!(points.id("a", slot(0)), Some(first));
        assert_eq!(points.id("b", slot(0)), Some(second));
    }

    #[test]
    fn an_unclaimed_tap_can_still_be_claimed_after_its_up() {
        let mut points = TouchPoints::default();
        let first = begin(&mut points, "a", 0);
        points.end("a", slot(0), InputTime::from_micros(2));
        let second = begin(&mut points, "a", 0);
        assert_ne!(first, second);
        assert!(!points.is_active(first));
        assert!(points.points[&first].ended.is_some());
        assert!(points.is_active(second));
    }

    #[test]
    fn ended_touches_do_not_pile_up() {
        let mut points = TouchPoints::default();
        for _ in 0..100 {
            begin(&mut points, "a", 0);
            points.end("a", slot(0), InputTime::from_micros(2));
        }
        assert_eq!(points.points.len(), MAX_ENDED);
        assert!(points.active.is_empty());
    }

    #[test]
    fn a_touch_that_is_not_the_shells_is_forgotten_at_its_end() {
        let mut points = TouchPoints::default();
        let id = begin(&mut points, "a", 0);
        points.points.get_mut(&id).unwrap().owner = Owner::Nobody;
        points.end("a", slot(0), InputTime::from_micros(2));
        assert!(points.points.is_empty());
        assert!(points.ended.is_empty());
    }

    #[test]
    fn client_slots_start_at_zero() {
        let mut points = TouchPoints::default();
        begin(&mut points, "a", 5);
        assert_eq!(points.free_client_slot(), slot(0));
    }
}
