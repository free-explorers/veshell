//! The applications' text fields, through `zwp_text_input_v3`: the
//! compositor is their input method, to tell which field has the keyboard
//! (a password's, see `docs/specifications/password_managers.md`) and to
//! insert text into it whole, whatever the keyboard layout.
//!
//! The protocol gives where the field's cursor is to an input method client
//! alone: the field is known by its window, not by its place in it.

use serde_json::json;
use smithay::reexports::wayland_protocols::wp::text_input::zv3::server::zwp_text_input_v3::{
    ContentHint, ContentPurpose,
};
use smithay::reexports::wayland_server::protocol::wl_surface::WlSurface;
use smithay::wayland::seat::WaylandFocus;
use smithay::wayland::text_input::{TextInputActivation, TextInputSeat};

use crate::backend::Backend;
use crate::state::State;
use crate::wayland::wayland::get_surface_id;

/// The text field that has the keyboard, if a client said so.
#[derive(Debug, Clone)]
pub struct TextField {
    /// The surface of its window.
    pub surface: WlSurface,
    pub purpose: ContentPurpose,
    /// Which activation it is: a field after another is a new one, even of
    /// the same window.
    pub activation: u64,
}

impl TextField {
    /// Whether it takes a password (or a PIN).
    pub fn is_secret(&self) -> bool {
        matches!(self.purpose, ContentPurpose::Password | ContentPurpose::Pin)
    }

    /// Whether text may be committed to it: a terminal reads key presses.
    pub fn takes_text(&self) -> bool {
        self.purpose != ContentPurpose::Terminal
    }
}

/// The text fields the applications have.
#[derive(Debug, Default)]
pub struct TextFields {
    pub active: Option<TextField>,
    activations: u64,
}

impl<BackendData: Backend + 'static> TextInputActivation for State<BackendData> {
    fn activated(&mut self, content_type: Option<(ContentHint, ContentPurpose)>) {
        let Some(surface) = self.seat.text_input().focus() else {
            return;
        };
        // A field activated just before its window lost the keyboard is
        // heard after it: it has the keyboard no longer.
        let has_keyboard = self
            .seat
            .get_keyboard()
            .and_then(|keyboard| keyboard.current_focus())
            .and_then(|focus| focus.wl_surface().map(|focus| focus.into_owned()))
            .is_some_and(|focus| focus == surface);
        if !has_keyboard {
            return;
        }
        self.text_fields.activations += 1;
        self.text_fields.active = Some(TextField {
            surface,
            purpose: content_type.map_or(ContentPurpose::Normal, |(_, purpose)| purpose),
            activation: self.text_fields.activations,
        });
        notify(self);
    }

    fn deactivated(&mut self) {
        if self.text_fields.active.take().is_some() {
            notify(self);
        }
    }
}

/// The surface of the active field is gone, and the field with it.
pub fn field_gone<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if state.text_fields.active.take().is_some() {
        notify(state);
    }
}

/// The keyboard went to [focus]: a field elsewhere no longer has it.
pub fn focus_changed<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    focus: Option<&WlSurface>,
) {
    let left = state
        .text_fields
        .active
        .as_ref()
        .is_some_and(|field| Some(&field.surface) != focus);
    if left {
        state.text_fields.active = None;
        notify(state);
    }
}

/// Commits [text] to the field of [surface] if it has one: whether it did.
pub fn commit<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    surface: &WlSurface,
    text: &str,
) -> bool {
    let text_input = state.seat.text_input();
    let mut committed = false;
    text_input.with_active_text_input(|field, field_surface| {
        if field_surface == surface {
            field.commit_string(Some(text.to_owned()));
            committed = true;
        }
    });
    if committed {
        text_input.done(false);
    }
    committed
}

/// Tells the shell which window's password field has the keyboard, if one
/// does.
fn notify<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let window = state
        .text_fields
        .active
        .as_ref()
        .filter(|field| field.is_secret())
        .and_then(|field| state.get_meta_window(get_surface_id(&field.surface)))
        .map(|window| window.id);
    crate::vault::manager::tell_shell(state, "vault_password_field", json!({ "window": window }));
}
