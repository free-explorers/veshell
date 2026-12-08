//! Files dragged out of the shell's Files application into a client.
//!
//! The drag itself is the shell's: Flutter draws the chip and follows the
//! pointer. When it moves over a client's surface, the shell asks the
//! compositor to carry it there as a Wayland drag-and-drop whose source is
//! the compositor itself, offering the files as file managers exchange them.
//! The client sees an ordinary drag enter, move and drop; the shell's
//! release is what drops it, and leaving the client cancels it.

use std::os::fd::OwnedFd;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use smithay::backend::input::{ButtonState, InputTime};
use smithay::input::dnd::{DnDGrab, DndAction, Source, SourceMetadata};
use smithay::input::pointer::{ButtonEvent, Focus, GrabStartData, MotionEvent};
use smithay::utils::{IsAlive, SERIAL_COUNTER};
use tracing::debug;

use crate::backend::Backend;
use crate::clipboard::{
    CopiedFiles, NativeSelection, GNOME_COPIED_FILES_MIME, TEXT_MIME_TYPES, URI_LIST_MIME,
};
use crate::state::State;

/// The left button, which drags in the shell.
const BTN_LEFT: u32 = 0x110;

/// The compositor's own drag source: the dragged files.
#[derive(Debug)]
pub struct FilesDragSource {
    selection: NativeSelection,
    alive: AtomicBool,
}

impl FilesDragSource {
    pub fn new(files: CopiedFiles) -> Self {
        Self {
            selection: NativeSelection::Files(Arc::new(files)),
            alive: AtomicBool::new(true),
        }
    }
}

/// The types a drag of files is offered as: a file manager's first, then
/// the URI list every toolkit reads, then the paths as text.
pub fn files_drag_mime_types() -> Vec<String> {
    [GNOME_COPIED_FILES_MIME, URI_LIST_MIME]
        .into_iter()
        .chain(TEXT_MIME_TYPES)
        .map(str::to_owned)
        .collect()
}

impl IsAlive for FilesDragSource {
    fn alive(&self) -> bool {
        self.alive.load(Ordering::Relaxed)
    }
}

impl Source for FilesDragSource {
    fn metadata(&self) -> Option<SourceMetadata> {
        // Only a copy: the shell does not remove what a client says it moved.
        Some(SourceMetadata {
            mime_types: files_drag_mime_types(),
            dnd_actions: vec![DndAction::Copy].into(),
        })
    }

    fn choose_action(&self, _action: DndAction) {}

    fn send(&self, mime_type: &str, fd: OwnedFd) {
        if !self.selection.send(mime_type, fd) {
            debug!(
                mime_type,
                "A drop target asked for a type the files are not offered as"
            );
        }
    }

    fn drop_performed(&self) {}

    fn cancel(&self) {
        self.alive.store(false, Ordering::Relaxed);
    }

    fn finished(&self) {
        self.alive.store(false, Ordering::Relaxed);
    }
}

/// Carries a drag of `files` into the client under the pointer. Refused
/// (false) unless a mouse button holds the drag: a touch drag stays in the
/// shell.
pub fn start_files_drag<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    files: CopiedFiles,
) -> bool {
    if !state
        .flutter_engine()
        .mouse_button_tracker
        .are_any_buttons_pressed()
    {
        return false;
    }
    let pointer = state.pointer.clone();
    let location = pointer.current_location();
    let start_data = GrabStartData {
        focus: None,
        button: BTN_LEFT,
        location,
    };
    let grab = DnDGrab::new_pointer(
        &state.display_handle,
        start_data,
        FilesDragSource::new(files),
        state.seat.clone(),
    );
    let serial = SERIAL_COUNTER.next_serial();
    pointer.set_grab(state, grab, serial, Focus::Keep);
    state.files_drag_active = true;
    // Enter the client at once rather than at the next motion.
    pointer.motion(
        state,
        state.client_pointer_focus(),
        &MotionEvent {
            location,
            serial: SERIAL_COUNTER.next_serial(),
            time: InputTime::now(),
        },
    );
    pointer.frame(state);
    true
}

/// Drops the files into the client under the pointer.
pub fn drop_files_drag<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if !std::mem::take(&mut state.files_drag_active) {
        return;
    }
    let pointer = state.pointer.clone();
    // No button is pressed for the pointer (the press went to the shell), so
    // this release leaves none, which is what drops.
    pointer.button(
        state,
        &ButtonEvent {
            serial: SERIAL_COUNTER.next_serial(),
            time: InputTime::now(),
            button: BTN_LEFT,
            state: ButtonState::Released,
        },
    );
    pointer.frame(state);
}

/// The drag left the client: it is the shell's again.
pub fn cancel_files_drag<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if !std::mem::take(&mut state.files_drag_active) {
        return;
    }
    let pointer = state.pointer.clone();
    pointer.unset_grab(state, SERIAL_COUNTER.next_serial(), InputTime::now());
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_files_drag_is_offered_as_file_managers_read_it() {
        let source = FilesDragSource::new(CopiedFiles {
            uris: vec!["file:///home/user/a.txt".to_owned()],
            paths: vec!["/home/user/a.txt".to_owned()],
            cut: false,
        });
        let metadata = source.metadata().unwrap();
        assert_eq!(metadata.mime_types[0], GNOME_COPIED_FILES_MIME);
        assert!(metadata.mime_types.contains(&URI_LIST_MIME.to_owned()));
        assert_eq!(metadata.dnd_actions.as_slice(), &[DndAction::Copy]);
        assert!(source.alive());
        source.cancel();
        assert!(!source.alive());
    }
}
