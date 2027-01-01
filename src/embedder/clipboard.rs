//! The clipboard as the compositor sees it: the payloads it offers itself (a
//! native screenshot, text or files copied in the shell) and reading the text
//! or files a client or Xwayland offers, for the shell's paste. The primary
//! selection (the text last selected, pasted by a middle click) goes the same
//! way, beside it.

use std::cell::RefCell;
use std::io::{ErrorKind, PipeReader, Read, Write};
use std::os::fd::OwnedFd;
use std::rc::Rc;
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use smithay::reexports::calloop::generic::Generic;
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::calloop::{Interest, Mode, PostAction, RegistrationToken};
use smithay::wayland::selection::data_device::{
    clear_data_device_selection, current_data_device_selection_userdata,
    request_data_device_client_selection, set_data_device_selection, SelectionRequestError,
};
use smithay::wayland::selection::primary_selection::{
    current_primary_selection_userdata, request_primary_client_selection, set_primary_selection,
    SelectionRequestError as PrimaryRequestError,
};
use smithay::wayland::selection::SelectionTarget;
use tracing::warn;
use zeroize::Zeroizing;

use crate::backend::Backend;
use crate::state::State;

pub const NATIVE_SCREENSHOT_MIME: &str = "application/x-veshell-screenshot";
pub const PNG_MIME: &str = "image/png";

/// The text MIME types, in the order a paste prefers them: UTF-8 first. The
/// shell offers all of them when it copies, as GTK does, so Wayland and X11
/// clients each find the name they ask for.
pub const TEXT_MIME_TYPES: [&str; 5] = [
    "text/plain;charset=utf-8",
    "UTF8_STRING",
    "text/plain",
    "STRING",
    "TEXT",
];

/// Files copied or cut, as GNOME/GTK file managers exchange them: `copy` or
/// `cut`, then one URI per line.
pub const GNOME_COPIED_FILES_MIME: &str = "x-special/gnome-copied-files";
/// Files as a URI list (RFC 2483), which every toolkit reads.
pub const URI_LIST_MIME: &str = "text/uri-list";
/// KDE's mark of a cut: `1` when the URI list was cut, not copied.
pub const KDE_CUT_SELECTION_MIME: &str = "application/x-kde-cutselection";

/// The types a paste of files reads, in the order it prefers them.
pub const FILES_MIME_TYPES: [&str; 2] = [GNOME_COPIED_FILES_MIME, URI_LIST_MIME];

/// The largest text a paste reads; a bigger offer is cut there.
const MAX_PASTE_BYTES: usize = 16 * 1024 * 1024;

/// How long a paste waits for the owner of the clipboard to write it.
const PASTE_TIMEOUT: Duration = Duration::from_secs(2);

/// Marks a secret for the clipboard managers (KDE's Klipper, and those
/// following it): `secret`, kept out of their history.
const PASSWORD_HINT_MIME: &str = "x-kde-passwordManagerHint";

/// A clipboard payload the compositor owns and serves itself.
#[derive(Debug, Clone)]
pub enum NativeSelection {
    /// A screenshot, offered as PNG.
    Screenshot(Arc<Vec<u8>>),
    /// Text copied in the shell.
    Text(Arc<String>),
    /// A password copied from a vault: text, marked as a secret for the
    /// clipboard managers that keep a history.
    Secret(Arc<Zeroizing<String>>),
    /// Files copied or cut in the shell: their `file://` URIs, and their
    /// paths for the clients that paste text.
    Files(Arc<CopiedFiles>),
}

/// Files on the clipboard, copied or cut.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopiedFiles {
    pub uris: Vec<String>,
    pub paths: Vec<String>,
    pub cut: bool,
}

impl CopiedFiles {
    /// The `x-special/gnome-copied-files` payload.
    pub fn gnome_copied_files(&self) -> String {
        let action = if self.cut { "cut" } else { "copy" };
        std::iter::once(action)
            .chain(self.uris.iter().map(String::as_str))
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// The `text/uri-list` payload: CRLF after each URI.
    pub fn uri_list(&self) -> String {
        self.uris.iter().map(|uri| format!("{uri}\r\n")).collect()
    }

    /// Reads a `x-special/gnome-copied-files` payload.
    pub fn parse_gnome_copied_files(payload: &str) -> Option<Self> {
        let mut lines = payload.lines();
        let cut = match lines.next()?.trim() {
            "cut" => true,
            "copy" => false,
            _ => return None,
        };
        let uris = uri_lines(lines);
        (!uris.is_empty()).then_some(Self {
            uris,
            paths: Vec::new(),
            cut,
        })
    }

    /// Reads a `text/uri-list` payload, which skips `#` comment lines.
    pub fn parse_uri_list(payload: &str, cut: bool) -> Option<Self> {
        let uris = uri_lines(payload.lines().filter(|line| !line.starts_with('#')));
        (!uris.is_empty()).then_some(Self {
            uris,
            paths: Vec::new(),
            cut,
        })
    }
}

fn uri_lines<'a>(lines: impl Iterator<Item = &'a str>) -> Vec<String> {
    lines
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(str::to_owned)
        .collect()
}

/// The user data of a compositor-set selection: `None` for one Xwayland
/// owns, which the compositor only relays.
pub type SelectionUserData = Option<NativeSelection>;

impl NativeSelection {
    /// The MIME types this payload is offered as.
    pub fn mime_types(&self) -> Vec<String> {
        match self {
            Self::Screenshot(_) => vec![PNG_MIME.to_owned(), NATIVE_SCREENSHOT_MIME.to_owned()],
            Self::Text(_) => TEXT_MIME_TYPES
                .iter()
                .map(|&mime| mime.to_owned())
                .collect(),
            Self::Secret(_) => TEXT_MIME_TYPES
                .iter()
                .chain([&PASSWORD_HINT_MIME])
                .map(|&mime| mime.to_owned())
                .collect(),
            Self::Files(files) => {
                let mut types = vec![GNOME_COPIED_FILES_MIME.to_owned(), URI_LIST_MIME.to_owned()];
                if files.cut {
                    types.push(KDE_CUT_SELECTION_MIME.to_owned());
                }
                types.extend(TEXT_MIME_TYPES.iter().map(|&mime| mime.to_owned()));
                types
            }
        }
    }

    /// The text this payload pastes as, when it is offered as text: copied
    /// files paste their paths, one per line.
    pub fn text(&self) -> Option<String> {
        match self {
            Self::Screenshot(_) => None,
            Self::Text(text) => Some(text.to_string()),
            Self::Secret(text) => Some(text.as_str().to_owned()),
            Self::Files(files) => Some(files.paths.join("\n")),
        }
    }

    /// Writes the payload to a requesting client's pipe when it is offered as
    /// `mime_type`. Returns whether it did: a type the payload is not offered
    /// as is refused rather than answered with the wrong bytes.
    pub fn send(&self, mime_type: &str, fd: OwnedFd) -> bool {
        let bytes: Arc<[u8]> = match self {
            Self::Screenshot(png)
                if mime_type == PNG_MIME || mime_type == NATIVE_SCREENSHOT_MIME =>
            {
                Arc::from(png.as_slice())
            }
            Self::Text(text) if TEXT_MIME_TYPES.contains(&mime_type) => Arc::from(text.as_bytes()),
            // Written from the secret itself, never copied where it is not
            // wiped.
            Self::Secret(text) if TEXT_MIME_TYPES.contains(&mime_type) => {
                write_in_background(fd, Bytes::Secret(text.clone()));
                return true;
            }
            Self::Secret(_) if mime_type == PASSWORD_HINT_MIME => Arc::from(b"secret".as_slice()),
            Self::Files(files) => match mime_type {
                GNOME_COPIED_FILES_MIME => Arc::from(files.gnome_copied_files().as_bytes()),
                URI_LIST_MIME => Arc::from(files.uri_list().as_bytes()),
                KDE_CUT_SELECTION_MIME if files.cut => Arc::from(b"1".as_slice()),
                _ if TEXT_MIME_TYPES.contains(&mime_type) => {
                    Arc::from(self.text().unwrap_or_default().as_bytes())
                }
                _ => return false,
            },
            _ => return false,
        };
        write_in_background(fd, Bytes::Shared(bytes));
        true
    }
}

/// What a selection writes to a client.
enum Bytes {
    Shared(Arc<[u8]>),
    Secret(Arc<Zeroizing<String>>),
}

impl Bytes {
    fn as_slice(&self) -> &[u8] {
        match self {
            Self::Shared(bytes) => bytes,
            Self::Secret(text) => text.as_bytes(),
        }
    }
}

/// Writes `bytes` to a client's pipe off the event loop: the client reads
/// at its own pace, and the loop serving it must not wait for it.
fn write_in_background(fd: OwnedFd, bytes: Bytes) {
    thread::spawn(move || {
        let bytes = bytes.as_slice();
        let mut file = std::fs::File::from(fd);
        let mut written = 0;
        while written < bytes.len() {
            match file.write(&bytes[written..]) {
                Ok(0) => break,
                Ok(count) => written += count,
                Err(error) if error.kind() == ErrorKind::WouldBlock => {
                    thread::sleep(Duration::from_millis(1));
                }
                Err(error) => {
                    warn!(?error, "Failed to write a selection");
                    break;
                }
            }
        }
    });
}

/// Makes `selection` the clipboard, for Wayland and X11 clients alike.
pub fn set_native_clipboard<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    selection: NativeSelection,
) {
    let mime_types = selection.mime_types();
    if let Some(xwm) = state
        .xwayland_state
        .as_mut()
        .and_then(|state| state.xwm.as_mut())
    {
        if let Err(error) = xwm.new_selection(SelectionTarget::Clipboard, Some(mime_types.clone()))
        {
            warn!(?error, "Failed to publish the clipboard to Xwayland");
        }
    }
    state.clipboard_mime_types = mime_types.clone();
    set_data_device_selection(
        &state.display_handle,
        &state.seat,
        mime_types,
        Some(selection),
    );
}

/// Makes `text` the primary selection, for Wayland and X11 clients alike: the
/// text selected in the shell, which a middle click pastes.
pub fn set_native_primary<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    text: String,
) {
    let selection = NativeSelection::Text(Arc::new(text));
    let mime_types = selection.mime_types();
    if let Some(xwm) = state
        .xwayland_state
        .as_mut()
        .and_then(|state| state.xwm.as_mut())
    {
        if let Err(error) = xwm.new_selection(SelectionTarget::Primary, Some(mime_types.clone())) {
            warn!(
                ?error,
                "Failed to publish the primary selection to Xwayland"
            );
        }
    }
    state.primary_mime_types = mime_types.clone();
    set_primary_selection(
        &state.display_handle,
        &state.seat,
        mime_types,
        Some(selection),
    );
}

/// Puts the secret [text] on the clipboard, and takes it away after
/// [lifetime] if it is still there: a password copied from a vault.
pub fn set_native_clipboard_for<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    text: Arc<Zeroizing<String>>,
    lifetime: Duration,
) {
    set_native_clipboard(state, NativeSelection::Secret(text.clone()));
    let cleared =
        state
            .loop_handle
            .insert_source(Timer::from_duration(lifetime), move |_, _, state| {
                let still_there =
                    current_data_device_selection_userdata(&state.seat).is_some_and(|selection| {
                        matches!(
                            selection.as_ref(),
                            Some(NativeSelection::Secret(current)) if Arc::ptr_eq(current, &text)
                        )
                    });
                if still_there {
                    clear_native_clipboard(state);
                }
                TimeoutAction::Drop
            });
    if cleared.is_err() {
        // Never left there for good.
        clear_native_clipboard(state);
    }
}

/// Empties the clipboard, for Wayland and X11 clients alike.
fn clear_native_clipboard<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if let Some(xwm) = state
        .xwayland_state
        .as_mut()
        .and_then(|state| state.xwm.as_mut())
    {
        if let Err(error) = xwm.new_selection(SelectionTarget::Clipboard, None) {
            warn!(?error, "Failed to clear the clipboard of Xwayland");
        }
    }
    state.clipboard_mime_types.clear();
    clear_data_device_selection(&state.display_handle, &state.seat);
}

/// Whether the clipboard offers text.
pub fn clipboard_has_text<BackendData: Backend + 'static>(state: &State<BackendData>) -> bool {
    state
        .clipboard_mime_types
        .iter()
        .any(|mime| TEXT_MIME_TYPES.contains(&mime.as_str()))
}

/// Reads the clipboard as text and hands it to `reply`: `None` when there is
/// no text to paste.
///
/// Text or files the shell copied are answered at once. Text a client or Xwayland owns
/// is read from a pipe on the event loop, which also serves that client, so
/// `reply` runs once the owner has written it, or after [`PASTE_TIMEOUT`].
pub fn read_clipboard_text<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    reply: impl FnOnce(Option<String>) + 'static,
) {
    if let Some(selection) = current_data_device_selection_userdata(&state.seat) {
        // What the shell copied (text, or files as their paths) is its own
        // to answer: no client or Xwayland holds it.
        if let Some(text) = selection.as_ref().and_then(NativeSelection::text) {
            drop(selection);
            reply(Some(text));
            return;
        }
    }
    read_text_as(state, SelectionTarget::Clipboard, reply);
}

/// Reads the primary selection as text and hands it to `reply`, as
/// [`read_clipboard_text`] does the clipboard.
pub fn read_primary_text<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    reply: impl FnOnce(Option<String>) + 'static,
) {
    if let Some(selection) = current_primary_selection_userdata(&state.seat) {
        if let Some(text) = selection.as_ref().and_then(NativeSelection::text) {
            drop(selection);
            reply(Some(text));
            return;
        }
    }
    read_text_as(state, SelectionTarget::Primary, reply);
}

/// Reads the text a client or Xwayland owns as `target`.
fn read_text_as<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    target: SelectionTarget,
    reply: impl FnOnce(Option<String>) + 'static,
) {
    read_selection_as(state, target, &TEXT_MIME_TYPES, move |read| {
        reply(read.map(|(_, bytes)| String::from_utf8_lossy(&bytes).into_owned()));
    });
}

/// Reads the clipboard as files and hands them to `reply`: `None` when it
/// holds none.
///
/// Files the shell copied are answered at once; a client's are read as
/// `x-special/gnome-copied-files`, which says whether they were cut, or else
/// as a URI list, cut when KDE marks it so.
pub fn read_clipboard_files<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    reply: impl FnOnce(Option<CopiedFiles>) + 'static,
) {
    if let Some(selection) = current_data_device_selection_userdata(&state.seat) {
        if let Some(NativeSelection::Files(files)) = selection.as_ref() {
            let files = CopiedFiles::clone(files);
            drop(selection);
            reply(Some(files));
            return;
        }
    }
    // KDE's mark is only read as offered: Dolphin's cut is rare enough that a
    // second read for it is not worth delaying every paste.
    let kde_cut = state
        .clipboard_mime_types
        .iter()
        .any(|mime| mime == KDE_CUT_SELECTION_MIME);
    read_selection_as(
        state,
        SelectionTarget::Clipboard,
        &FILES_MIME_TYPES,
        move |read| {
            let files = read.and_then(|(mime_type, bytes)| {
                let payload = String::from_utf8_lossy(&bytes);
                if mime_type == GNOME_COPIED_FILES_MIME {
                    CopiedFiles::parse_gnome_copied_files(&payload)
                } else {
                    CopiedFiles::parse_uri_list(&payload, kde_cut)
                }
            });
            reply(files);
        },
    );
}

/// Reads the selection `target` as the first of `mime_types` it is offered as, and
/// hands that type and the bytes to `reply`: `None` when it is offered as none
/// of them, or the owner did not write it in time.
fn read_selection_as<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    target: SelectionTarget,
    mime_types: &[&'static str],
    reply: impl FnOnce(Option<(&'static str, Vec<u8>)>) + 'static,
) {
    // Only the offered types are asked for: Xwayland answers any request,
    // offered or not, with an empty payload.
    let available = match target {
        SelectionTarget::Clipboard => &state.clipboard_mime_types,
        SelectionTarget::Primary => &state.primary_mime_types,
    };
    let offered: Vec<&'static str> = mime_types
        .iter()
        .copied()
        .filter(|&mime| available.iter().any(|offered| offered == mime))
        .collect();
    let Ok((reader, writer)) = std::io::pipe() else {
        reply(None);
        return;
    };
    let mut writer = Some(OwnedFd::from(writer));
    for mime_type in offered {
        let fd = writer
            .take()
            .expect("the write end is only handed out once");
        match request_selection(state, target, mime_type, fd) {
            Ok(()) => {
                watch_paste(
                    state,
                    reader,
                    Box::new(move |bytes: Option<Vec<u8>>| {
                        reply(bytes.map(|bytes| (mime_type, bytes)))
                    }),
                );
                return;
            }
            // Not offered as this type: try the next one with the same pipe.
            Err((Some(fd), SelectionRequestError::InvalidMimetype)) => writer = Some(fd),
            Err(_) => break,
        }
    }
    reply(None);
}

/// Asks the owner of the selection `target` to write it as `mime_type` into `fd`.
/// On failure, the descriptor comes back when it was not handed out.
fn request_selection<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    target: SelectionTarget,
    mime_type: &str,
    fd: OwnedFd,
) -> Result<(), (Option<OwnedFd>, SelectionRequestError)> {
    // The request consumes the descriptor even when it fails, so a copy is
    // kept to try the next MIME type.
    let spare = fd.try_clone().ok();
    let requested = match target {
        SelectionTarget::Clipboard => {
            request_data_device_client_selection(&state.seat, mime_type.to_owned(), fd)
        }
        SelectionTarget::Primary => request_primary_client_selection(
            &state.seat,
            mime_type.to_owned(),
            fd,
        )
        .map_err(|error| match error {
            PrimaryRequestError::InvalidMimetype => SelectionRequestError::InvalidMimetype,
            PrimaryRequestError::ServerSideSelection => SelectionRequestError::ServerSideSelection,
            PrimaryRequestError::NoSelection => SelectionRequestError::NoSelection,
        }),
    };
    match requested {
        Ok(()) => Ok(()),
        // A compositor-set selection offered as this type: Xwayland's (the
        // shell's own text was answered before), which the compositor relays.
        Err(SelectionRequestError::ServerSideSelection) => {
            let Some(fd) = spare else {
                return Err((None, SelectionRequestError::ServerSideSelection));
            };
            match state
                .xwayland_state
                .as_mut()
                .and_then(|state| state.xwm.as_mut())
            {
                Some(xwm) => xwm
                    .send_selection(target, mime_type.to_owned(), fd)
                    .map_err(|error| {
                        warn!(?error, ?target, "Failed to read the Xwayland selection");
                        (None, SelectionRequestError::ServerSideSelection)
                    }),
                None => Err((None, SelectionRequestError::ServerSideSelection)),
            }
        }
        Err(error) => Err((spare, error)),
    }
}

/// A paste in progress: what was read so far, the reply still owed, and the
/// sources to remove once it is answered.
struct PendingPaste {
    bytes: Vec<u8>,
    reply: Option<Box<dyn FnOnce(Option<Vec<u8>>)>>,
    reader_token: Option<RegistrationToken>,
    timer_token: Option<RegistrationToken>,
}

impl PendingPaste {
    /// Answers the paste once; a later call does nothing.
    fn finish(&mut self, bytes: Option<Vec<u8>>) {
        if let Some(reply) = self.reply.take() {
            reply(bytes);
        }
    }
}

/// Reads the pipe on the event loop until the owner closes it, then replies
/// with the bytes; gives up with no text after [`PASTE_TIMEOUT`].
fn watch_paste<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    reader: PipeReader,
    reply: Box<dyn FnOnce(Option<Vec<u8>>)>,
) {
    let pending = Rc::new(RefCell::new(PendingPaste {
        bytes: Vec::new(),
        reply: Some(reply),
        reader_token: None,
        timer_token: None,
    }));

    let read_pending = pending.clone();
    let reader_token = state.loop_handle.insert_source(
        Generic::new(reader, Interest::READ, Mode::Level),
        move |_, reader, state| {
            let mut pending = read_pending.borrow_mut();
            let mut chunk = [0u8; 64 * 1024];
            // Level-triggered readiness: this read does not block.
            let done = match (&**reader).read(&mut chunk) {
                Ok(0) => true,
                Ok(count) => {
                    pending.bytes.extend_from_slice(&chunk[..count]);
                    pending.bytes.len() >= MAX_PASTE_BYTES
                }
                Err(error) if error.kind() == ErrorKind::Interrupted => false,
                Err(error) => {
                    warn!(?error, "Failed to read a selection");
                    true
                }
            };
            if !done {
                return Ok(PostAction::Continue);
            }
            pending.bytes.truncate(MAX_PASTE_BYTES);
            let bytes = std::mem::take(&mut pending.bytes);
            pending.finish(Some(bytes));
            if let Some(token) = pending.timer_token.take() {
                state.loop_handle.remove(token);
            }
            pending.reader_token = None;
            Ok(PostAction::Remove)
        },
    );
    let Ok(reader_token) = reader_token else {
        pending.borrow_mut().finish(None);
        return;
    };
    pending.borrow_mut().reader_token = Some(reader_token);

    let timer_pending = pending.clone();
    let timer_token =
        state
            .loop_handle
            .insert_source(Timer::from_duration(PASTE_TIMEOUT), move |_, _, state| {
                let mut pending = timer_pending.borrow_mut();
                warn!("The owner of a selection did not write it in time");
                pending.finish(None);
                if let Some(token) = pending.reader_token.take() {
                    state.loop_handle.remove(token);
                }
                pending.timer_token = None;
                TimeoutAction::Drop
            });
    pending.borrow_mut().timer_token = timer_token.ok();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read_all(reader: PipeReader) -> Vec<u8> {
        let mut bytes = Vec::new();
        let mut reader = reader;
        reader.read_to_end(&mut bytes).unwrap();
        bytes
    }

    #[test]
    fn text_is_sent_as_each_text_type() {
        let selection = NativeSelection::Text(Arc::new("héllo".to_owned()));
        for mime_type in TEXT_MIME_TYPES {
            let (reader, writer) = std::io::pipe().unwrap();
            assert!(selection.send(mime_type, OwnedFd::from(writer)));
            assert_eq!(read_all(reader), "héllo".as_bytes(), "{mime_type}");
        }
    }

    #[test]
    fn a_secret_is_text_marked_for_the_clipboard_managers() {
        let secret = NativeSelection::Secret(Arc::new(Zeroizing::new("hunter2".to_owned())));
        assert!(secret.mime_types().contains(&PASSWORD_HINT_MIME.to_owned()));
        let (reader, writer) = std::io::pipe().unwrap();
        assert!(secret.send("text/plain", OwnedFd::from(writer)));
        assert_eq!(read_all(reader), b"hunter2");
        let (reader, writer) = std::io::pipe().unwrap();
        assert!(secret.send(PASSWORD_HINT_MIME, OwnedFd::from(writer)));
        assert_eq!(read_all(reader), b"secret");
    }

    #[test]
    fn copied_files_paste_as_their_paths() {
        let files = NativeSelection::Files(Arc::new(CopiedFiles {
            uris: vec!["file:///a".to_owned(), "file:///b%20c".to_owned()],
            paths: vec!["/a".to_owned(), "/b c".to_owned()],
            cut: false,
        }));
        assert_eq!(files.text().as_deref(), Some("/a\n/b c"));
        let screenshot = NativeSelection::Screenshot(Arc::new(vec![]));
        assert_eq!(screenshot.text(), None);
    }

    #[test]
    fn a_payload_refuses_a_type_it_is_not_offered_as() {
        let text = NativeSelection::Text(Arc::new("text".to_owned()));
        let (_reader, writer) = std::io::pipe().unwrap();
        assert!(!text.send(PNG_MIME, OwnedFd::from(writer)));

        let screenshot = NativeSelection::Screenshot(Arc::new(vec![1, 2, 3]));
        let (_reader, writer) = std::io::pipe().unwrap();
        assert!(!screenshot.send("text/plain", OwnedFd::from(writer)));
    }

    #[test]
    fn each_payload_offers_the_types_it_sends() {
        let text = NativeSelection::Text(Arc::new(String::new()));
        assert_eq!(text.mime_types().len(), TEXT_MIME_TYPES.len());
        let screenshot = NativeSelection::Screenshot(Arc::new(Vec::new()));
        assert_eq!(screenshot.mime_types(), [PNG_MIME, NATIVE_SCREENSHOT_MIME]);
    }

    fn copied(cut: bool) -> CopiedFiles {
        CopiedFiles {
            uris: vec![
                "file:///home/me/a%20b.txt".to_owned(),
                "file:///home/me/dir".to_owned(),
            ],
            paths: vec!["/home/me/a b.txt".to_owned(), "/home/me/dir".to_owned()],
            cut,
        }
    }

    fn sent(selection: &NativeSelection, mime_type: &str) -> String {
        let (reader, writer) = std::io::pipe().unwrap();
        assert!(
            selection.send(mime_type, OwnedFd::from(writer)),
            "{mime_type}"
        );
        String::from_utf8(read_all(reader)).unwrap()
    }

    #[test]
    fn files_are_sent_as_file_managers_read_them() {
        let selection = NativeSelection::Files(Arc::new(copied(false)));
        assert_eq!(
            sent(&selection, GNOME_COPIED_FILES_MIME),
            "copy\nfile:///home/me/a%20b.txt\nfile:///home/me/dir"
        );
        assert_eq!(
            sent(&selection, URI_LIST_MIME),
            "file:///home/me/a%20b.txt\r\nfile:///home/me/dir\r\n"
        );
        assert_eq!(
            sent(&selection, "text/plain"),
            "/home/me/a b.txt\n/home/me/dir"
        );
        assert!(!selection
            .mime_types()
            .contains(&KDE_CUT_SELECTION_MIME.to_owned()));

        let cut = NativeSelection::Files(Arc::new(copied(true)));
        assert!(sent(&cut, GNOME_COPIED_FILES_MIME).starts_with("cut\n"));
        assert_eq!(sent(&cut, KDE_CUT_SELECTION_MIME), "1");
    }

    #[test]
    fn copied_files_read_back() {
        let files = copied(true);
        let read = CopiedFiles::parse_gnome_copied_files(&files.gnome_copied_files()).unwrap();
        assert_eq!((read.uris, read.cut), (files.uris.clone(), true));

        let read =
            CopiedFiles::parse_uri_list("# a comment\r\nfile:///a\r\n\r\nfile:///b\r\n", false)
                .unwrap();
        assert_eq!(read.uris, ["file:///a", "file:///b"]);
        assert!(!read.cut);

        assert_eq!(
            CopiedFiles::parse_gnome_copied_files("move\nfile:///a"),
            None
        );
        assert_eq!(CopiedFiles::parse_gnome_copied_files("copy\n"), None);
    }
}
