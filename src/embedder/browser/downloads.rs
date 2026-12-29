//! What the pages download, saved in the user's downloads: each download is
//! reported as it goes, to the tile of the page that asked for it, and may be
//! cancelled. It goes on once its page is closed.

use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant};

use gtk4::{glib, prelude::*};
use webkit6::prelude::*;

use super::asks;
use super::helper::Helper;
use super::ipc::{DownloadState, DownloadStatus, Event};

/// The least time between two reports of a download's progress.
const REPORT_INTERVAL: Duration = Duration::from_millis(250);

/// Names the tile of a web view.
const TILE: &str = "veshell-tile";

/// Marks a download that the user saves: it asks where.
const SAVED: &str = "veshell-saved";

/// The downloads under way, by id.
#[derive(Default)]
pub struct Downloads(RefCell<HashMap<String, Download>>);

struct Download {
    download: webkit6::Download,
    /// Where it is saved, once decided.
    path: PathBuf,
    /// Kept for it: a private page's goes with the last private page, and
    /// its downloads with it.
    _session: webkit6::NetworkSession,
}

impl Downloads {
    pub fn cancel(&self, id: &str) {
        let download = self
            .0
            .borrow()
            .get(id)
            .map(|download| download.download.clone());
        if let Some(download) = download {
            download.cancel();
        }
    }

    /// Whether a download under way is to be saved at [path], which may not
    /// be there yet.
    fn takes(&self, path: &Path) -> bool {
        self.0
            .borrow()
            .values()
            .any(|download| download.path == path)
    }
}

/// What [view] downloads is [tile]'s.
pub fn set_tile(view: &webkit6::WebView, tile: &str) {
    // Only read below, as the same type.
    unsafe { view.set_data(TILE, tile.to_owned()) };
}

/// The tile what [view] downloads is of.
pub fn tile_of(view: &webkit6::WebView) -> Option<String> {
    unsafe { view.data::<String>(TILE).map(|tile| tile.as_ref().clone()) }
}

/// Downloads what [view] goes to and cannot show, or is told to save (WebKit
/// drops the former). [on_alone], if any, is called when nothing else ever showed in it.
pub fn connect(view: &webkit6::WebView, on_alone: Option<impl Fn() + Clone + 'static>) {
    view.connect_decide_policy(move |view, decision, kind| {
        if kind != webkit6::PolicyDecisionType::Response {
            return false;
        }
        let Some(response) = decision.downcast_ref::<webkit6::ResponsePolicyDecision>() else {
            return false;
        };
        let is_attachment = header(response.response(), "Content-Disposition")
            .is_some_and(|value| is_attachment(&value));
        if !response.is_main_frame_main_resource()
            || (response.is_mime_type_supported() && !is_attachment)
        {
            return false;
        }
        decision.download();
        let is_empty = view
            .back_forward_list()
            .is_none_or(|list| list.current_item().is_none());
        if let Some(on_alone) = on_alone.clone().filter(|_| is_empty) {
            // Once the download no longer needs the page it comes from.
            glib::idle_add_local_once(on_alone);
        }
        true
    });
}

fn header(response: Option<webkit6::URIResponse>, name: &str) -> Option<String> {
    response?.http_headers()?.one(name).map(String::from)
}

/// Whether a `Content-Disposition` says to save rather than to show.
fn is_attachment(disposition: &str) -> bool {
    disposition
        .split(';')
        .next()
        .is_some_and(|kind| kind.trim().eq_ignore_ascii_case("attachment"))
}

/// Whether [download], which WebKit says finished, was cut off: it takes a
/// connection closed too soon for the end of the file.
fn is_cut_off(download: &webkit6::Download) -> bool {
    let total = download
        .response()
        .map(|response| response.content_length())
        .unwrap_or_default();
    // An encoded one is received decoded, at another size.
    download.received_data_length() < total
        && header(download.response(), "Content-Encoding").is_none()
}

/// Saves what [session]'s pages download in the user's downloads, under a
/// name not taken yet (WebKit fails on one that is).
pub fn save(helper: &Rc<Helper>, session: &webkit6::NetworkSession) {
    let weak = Rc::downgrade(helper);
    session.connect_download_started(move |session, download| {
        let (weak, session) = (weak.clone(), session.clone());
        // Its page may be gone later: a pop-up opened for a download closes.
        let tile = download.web_view().and_then(|view| tile_of(&view));
        let private = session.is_ephemeral();
        let id = uuid::Uuid::new_v4().to_string();
        let failed = Rc::new(Cell::new(None));
        download.connect_decide_destination({
            let (weak, id, tile) = (weak.clone(), id.clone(), tile.clone());
            move |download, name| {
                let Some(helper) = weak.upgrade().filter(|_| !asks::is_copy(download)) else {
                    return false;
                };
                let start = {
                    let (id, tile, session) = (id.clone(), tile.clone(), session.clone());
                    let download = download.clone();
                    move |helper: &Helper, path: PathBuf| {
                        download.set_destination(&path.to_string_lossy());
                        helper.downloads.0.borrow_mut().insert(
                            id.clone(),
                            Download {
                                download: download.clone(),
                                path: path.clone(),
                                _session: session,
                            },
                        );
                        report(
                            helper,
                            &tile,
                            &id,
                            &path,
                            &download,
                            DownloadStatus::Running,
                            private,
                        );
                    }
                };
                let directory = downloads_directory();
                match &tile {
                    Some(tile) if is_saved(download) || helper.asks_download_location() => {
                        let origin = download
                            .web_view()
                            .map(|view| asks::origin(&view))
                            .unwrap_or_default();
                        // It waits for its destination meanwhile.
                        let download = download.clone();
                        asks::place(
                            &helper,
                            tile,
                            origin,
                            &file_name(name),
                            &directory,
                            move |helper, place| match place {
                                Some(place) => start(helper, free_place(helper, &place)),
                                None => download.cancel(),
                            },
                        );
                    }
                    _ => start(
                        &helper,
                        free_place(&helper, &directory.join(file_name(name))),
                    ),
                }
                true
            }
        });
        download.connect_received_data({
            let (weak, id, tile) = (weak.clone(), id.clone(), tile.clone());
            let reported = Cell::new(Instant::now());
            move |download, _| {
                if reported.get().elapsed() < REPORT_INTERVAL {
                    return;
                }
                let Some(helper) = weak.upgrade() else {
                    return;
                };
                let path = helper
                    .downloads
                    .0
                    .borrow()
                    .get(&id)
                    .map(|download| download.path.clone());
                if let Some(path) = path {
                    reported.set(Instant::now());
                    report(
                        &helper,
                        &tile,
                        &id,
                        &path,
                        download,
                        DownloadStatus::Running,
                        private,
                    );
                }
            }
        });
        // One that fails finishes too, after.
        download.connect_failed({
            let failed = failed.clone();
            move |_, error| {
                failed.set(Some(
                    if error.matches(webkit6::DownloadError::CancelledByUser) {
                        DownloadStatus::Cancelled
                    } else {
                        DownloadStatus::Failed
                    },
                ));
            }
        });
        download.connect_finished(move |download| {
            let Some(helper) = weak.upgrade() else {
                return;
            };
            let Some(Download { path, .. }) = helper.downloads.0.borrow_mut().remove(&id) else {
                return;
            };
            let status = failed.take().unwrap_or_else(|| {
                if is_cut_off(download) {
                    let _ = std::fs::remove_file(&path);
                    DownloadStatus::Failed
                } else {
                    DownloadStatus::Finished
                }
            });
            report(&helper, &tile, &id, &path, download, status, private);
        });
    });
}

/// Saves what is at [uri], which [view] shows or links to, where the user
/// says.
pub fn save_uri(view: &webkit6::WebView, uri: &str) {
    if let Some(download) = view.download_uri(uri) {
        // Asked for its destination later, from the main loop.
        unsafe { download.set_data(SAVED, ()) };
    }
}

fn is_saved(download: &webkit6::Download) -> bool {
    unsafe { download.data::<()>(SAVED) }.is_some()
}

/// Saves the page [view] shows where the user says, as [tile]'s: a web page
/// in one file with all it shows, anything else (an image, a PDF) as it is.
pub fn save_page(helper: &Rc<Helper>, tile: &str, view: &webkit6::WebView) {
    let Some(uri) = view.uri().filter(|uri| !uri.starts_with("about:")) else {
        return;
    };
    let mime_type = view
        .main_resource()
        .and_then(|resource| resource.response())
        .and_then(|response| response.mime_type());
    if mime_type.is_some_and(|kind| kind != "text/html" && kind != "application/xhtml+xml") {
        save_uri(view, &uri);
        return;
    }
    let title = view.title().unwrap_or_default();
    let host = glib::Uri::parse(&uri, glib::UriFlags::NONE)
        .ok()
        .and_then(|uri| uri.host())
        .unwrap_or_default();
    let name = page_file_name(&title, &host);
    let (owner, shown) = (tile.to_owned(), view.clone());
    asks::place(
        helper,
        tile,
        asks::origin(view),
        &name,
        &downloads_directory(),
        move |helper, place| {
            if let Some(place) = place {
                write_page(helper, owner, &shown, free_place(helper, &place));
            }
        },
    );
}

/// Writes the web page [view] shows to [path], as [tile]'s.
fn write_page(helper: &Rc<Helper>, tile: String, view: &webkit6::WebView, path: PathBuf) {
    let state = DownloadState {
        id: uuid::Uuid::new_v4().to_string(),
        path: path.to_string_lossy().into_owned(),
        received: 0,
        total: 0,
        status: DownloadStatus::Failed,
        private: view
            .network_session()
            .is_some_and(|session| session.is_ephemeral()),
    };
    let helper = helper.clone();
    // Its name is taken from now on, for another save asked meanwhile.
    if let Err(error) = std::fs::File::create_new(&path) {
        tracing::warn!("{} is not saved: {error}", path.display());
        helper.send(&Event::Download {
            tile,
            download: state,
        });
        return;
    }
    view.save_to_file(
        &gtk4::gio::File::for_path(&path),
        webkit6::SaveMode::Mhtml,
        gtk4::gio::Cancellable::NONE,
        move |result| {
            let mut state = state;
            match result {
                Ok(()) => {
                    state.status = DownloadStatus::Finished;
                    state.received = std::fs::metadata(&path)
                        .map(|metadata| metadata.len())
                        .unwrap_or_default();
                }
                Err(error) => {
                    tracing::warn!("{} is not saved: {error}", path.display());
                    let _ = std::fs::remove_file(&path);
                }
            }
            helper.send(&Event::Download {
                tile,
                download: state,
            });
        },
    );
}

/// The file name of a page: its [title], else its [host].
fn page_file_name(title: &str, host: &str) -> String {
    const LONGEST: usize = 120;
    let clean = |text: &str| {
        let text: String = text
            .chars()
            .map(|character| match character {
                '/' | '\\' => '-',
                character if character.is_control() => ' ',
                character => character,
            })
            .collect();
        // Not a hidden file, nor one too long a name for a file system, which
        // counts bytes.
        let text = text.trim_start_matches(['.', ' ']);
        let end = (0..=text.len().min(LONGEST))
            .rev()
            .find(|&end| text.is_char_boundary(end))
            .unwrap_or_default();
        text[..end].trim().to_owned()
    };
    let name = [title, host]
        .into_iter()
        .map(clean)
        .find(|name| !name.is_empty())
        .unwrap_or_else(|| "page".to_owned());
    format!("{name}.mhtml")
}

/// The user's downloads, made if missing.
fn downloads_directory() -> PathBuf {
    let directory =
        glib::user_special_dir(glib::UserDirectory::Downloads).unwrap_or_else(glib::home_dir);
    let _ = std::fs::create_dir_all(&directory);
    directory
}

fn report(
    helper: &Helper,
    tile: &Option<String>,
    id: &str,
    path: &Path,
    download: &webkit6::Download,
    status: DownloadStatus,
    private: bool,
) {
    let Some(tile) = tile else {
        return;
    };
    helper.send(&Event::Download {
        tile: tile.clone(),
        download: DownloadState {
            id: id.to_owned(),
            path: path.to_string_lossy().into_owned(),
            received: download.received_data_length(),
            total: download
                .response()
                .map(|response| response.content_length())
                .unwrap_or_default(),
            status,
            private,
        },
    });
}

/// The name a server gives a file, without the folders it may name.
fn file_name(name: &str) -> String {
    Path::new(name)
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_else(|| "download".to_owned())
}

/// [place], numbered when it is taken: nothing is ever written over.
fn free_place(helper: &Helper, place: &Path) -> PathBuf {
    let name = place.file_name().unwrap_or_default().to_string_lossy();
    let directory = place.parent().unwrap_or(Path::new("/"));
    free_path(directory, &name, |path| helper.downloads.takes(path))
}

/// [name] in [directory], numbered when it is there or [taken]:
/// `report (2).pdf`.
fn free_path(directory: &Path, name: &str, taken: impl Fn(&Path) -> bool) -> PathBuf {
    let is_free = |path: &PathBuf| !path.exists() && !taken(path);
    let name = Path::new(name)
        .file_name()
        .unwrap_or(std::ffi::OsStr::new("download"));
    let path = directory.join(name);
    if is_free(&path) {
        return path;
    }
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let extension = path
        .extension()
        .map(|extension| format!(".{}", extension.to_string_lossy()))
        .unwrap_or_default();
    (2..)
        .map(|number| directory.join(format!("{stem} ({number}){extension}")))
        .find(is_free)
        .unwrap_or_else(|| path.clone())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_attachment_is_saved() {
        assert!(is_attachment("attachment"));
        assert!(is_attachment("Attachment; filename=\"a.html\""));
        assert!(!is_attachment("inline; filename=attachment"));
    }

    #[test]
    fn a_page_is_named_by_its_title() {
        assert_eq!(
            page_file_name("News / today", "a.org"),
            "News - today.mhtml"
        );
        assert_eq!(page_file_name("../.hidden", ""), "-.hidden.mhtml");
        assert_eq!(page_file_name(" ", "a.org"), "a.org.mhtml");
        assert_eq!(page_file_name("", ""), "page.mhtml");
        assert!(page_file_name(&"é".repeat(200), "").len() <= 126);
    }

    #[test]
    fn a_taken_name_is_numbered() {
        let directory =
            std::env::temp_dir().join(format!("veshell-downloads-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&directory).unwrap();
        let free = |name: &str| free_path(&directory, name, |_| false);

        assert_eq!(free("a.pdf"), directory.join("a.pdf"));
        std::fs::write(directory.join("a.pdf"), "").unwrap();
        assert_eq!(free("a.pdf"), directory.join("a (2).pdf"));
        std::fs::write(directory.join("a (2).pdf"), "").unwrap();
        assert_eq!(free("a.pdf"), directory.join("a (3).pdf"));
        // Another download is to be there.
        let under_way = directory.join("a (3).pdf");
        assert_eq!(
            free_path(&directory, "a.pdf", |path| path == under_way),
            directory.join("a (4).pdf")
        );
        // Never out of the downloads.
        assert_eq!(free("../b.pdf"), directory.join("b.pdf"));
        std::fs::remove_dir_all(directory).unwrap();
    }
}
