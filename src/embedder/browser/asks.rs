//! What a page asks the user, which the shell draws (see
//! `docs/specifications/browser.md`): `alert`, `confirm` and `prompt`,
//! leaving a page, permissions, a server's user name and password, files to
//! send, a list's options and the context menu.
//!
//! Each is held under a number until the shell answers ([`Asks::answer`]),
//! and withdrawn when its page goes ([`Asks::withdraw`]). Nothing waits on
//! the main loop meanwhile: the other pages go on.

use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

use gtk4::prelude::*;
use gtk4::{gdk, glib};
use webkit6::prelude::*;

use super::downloads;
use super::helper::Helper;
use super::ipc::{Answer, Ask, Event, FileFilter, FilePattern, MenuEntry, SelectOption};

/// The script world of the Browser's own, in every page.
pub const WORLD: &str = "veshell";

/// Remembers what the context menu was opened on, for its media entries, and
/// drops the click of the next long press: WebKit opens a long press's menu
/// with a press it never releases, and releases it as the next one starts,
/// which clicks what the first was on. Only a click without a press of its own
/// is dropped; one from the keyboard or a script counts none (`detail`).
pub const MENU_SCRIPT: &str = r#"{
  let menuOpened = false;
  addEventListener('contextmenu', (event) => {
    globalThis.menuMedia = event.composedPath().find((node) => node instanceof HTMLMediaElement);
    menuOpened = true;
  }, true);
  addEventListener('mousedown', () => { menuOpened = false; }, true);
  addEventListener('click', (event) => {
    if (menuOpened && event.isTrusted && event.detail > 0) {
      event.preventDefault();
      event.stopImmediatePropagation();
    }
  }, true);
}"#;

/// How long the page's window takes to have the keyboard back from the
/// shell's menu: only the client with the keyboard may set the clipboard.
const FOCUS_DELAY: Duration = Duration::from_millis(60);

enum Pending {
    Script(webkit6::ScriptDialog),
    Permission(webkit6::PermissionRequest),
    Auth(webkit6::AuthenticationRequest),
    Files(webkit6::FileChooserRequest),
    Save(OnPlace),
    Select(webkit6::OptionMenu),
    Menu(MenuTarget),
}

/// What a file to save waits for: where the user wants it, or nothing when
/// they do not want it any more.
type OnPlace = Box<dyn FnOnce(&Rc<Helper>, Option<PathBuf>)>;

/// What the context menu was opened on.
struct MenuTarget {
    view: webkit6::WebView,
    link: String,
    image: String,
    media: String,
}

/// The questions the shell has not answered yet.
#[derive(Default)]
pub struct Asks {
    last: Cell<u64>,
    /// With the tile whose page asked.
    pending: RefCell<HashMap<u64, (String, Pending)>>,
}

impl Asks {
    fn hold(&self, tile: &str, pending: Pending) -> u64 {
        let id = self.last.get() + 1;
        self.last.set(id);
        self.pending
            .borrow_mut()
            .insert(id, (tile.to_owned(), pending));
        id
    }

    fn take(&self, id: u64) -> Option<(String, Pending)> {
        self.pending.borrow_mut().remove(&id)
    }

    /// The shell answered question [id].
    pub fn answer(&self, helper: &Rc<Helper>, id: u64, answer: &Answer) {
        if let Some((tile, pending)) = self.take(id) {
            resolve(helper, &tile, pending, answer);
        }
    }

    /// [tile]'s page went: what it asked is answered as refused.
    pub fn withdraw(&self, helper: &Rc<Helper>, tile: &str) {
        let ids: Vec<u64> = self
            .pending
            .borrow()
            .iter()
            .filter(|(_, (owner, _))| owner == tile)
            .map(|(id, _)| *id)
            .collect();
        for id in ids {
            self.answer(helper, id, &Answer::default());
            helper.send(&Event::AskWithdrawn {
                tile: tile.to_owned(),
                id,
            });
        }
    }
}

fn resolve(helper: &Rc<Helper>, tile: &str, pending: Pending, answer: &Answer) {
    match pending {
        Pending::Script(dialog) => {
            match dialog.dialog_type() {
                webkit6::ScriptDialogType::Confirm
                | webkit6::ScriptDialogType::BeforeUnloadConfirm => {
                    dialog.confirm_set_confirmed(answer.accepted)
                }
                webkit6::ScriptDialogType::Prompt if answer.accepted => {
                    dialog.prompt_set_text(&answer.text)
                }
                _ => {}
            }
            // The page's scripts go on.
            dialog.close();
        }
        Pending::Permission(request) if answer.accepted => request.allow(),
        Pending::Permission(request) => request.deny(),
        Pending::Auth(request) if answer.accepted => {
            request.authenticate(Some(&webkit6::Credential::new(
                &answer.text,
                &answer.password,
                webkit6::CredentialPersistence::ForSession,
            )))
        }
        Pending::Auth(request) => request.cancel(),
        Pending::Files(request) if answer.accepted && !answer.files.is_empty() => {
            let files: Vec<&str> = answer.files.iter().map(String::as_str).collect();
            request.select_files(&files);
        }
        Pending::Files(request) => request.cancel(),
        Pending::Save(on_place) => {
            let path = answer.files.first().filter(|_| answer.accepted);
            on_place(helper, path.map(PathBuf::from));
        }
        Pending::Select(menu) => {
            if let Some(index) = answer.index.filter(|_| answer.accepted) {
                menu.activate_item(index);
            }
            menu.close();
        }
        Pending::Menu(target) if answer.accepted => {
            run_menu_entry(helper, tile, target, &answer.text)
        }
        Pending::Menu(_) => {}
    }
}

/// Asks where [tile]'s page at [origin] saves a file, as [name] in [folder]
/// unless the user says otherwise.
pub fn place(
    helper: &Rc<Helper>,
    tile: &str,
    origin: String,
    name: &str,
    folder: &Path,
    on_place: impl FnOnce(&Rc<Helper>, Option<PathBuf>) + 'static,
) {
    let id = helper.asks.hold(tile, Pending::Save(Box::new(on_place)));
    helper.send(&Event::Asked {
        tile: tile.to_owned(),
        id,
        origin,
        ask: Ask::Save {
            name: name.to_owned(),
            folder: folder.to_string_lossy().into_owned(),
        },
    });
}

/// The site [view] is on, as the shell names it: `https://example.org`.
pub fn origin(view: &webkit6::WebView) -> String {
    origin_of(&view.uri().unwrap_or_default())
}

/// The site of [uri], empty for a page of none (`about:blank`, one that has
/// loaded nothing yet): WebKit has no text for its origin.
fn origin_of(uri: &str) -> String {
    match url::Url::parse(uri) {
        Ok(uri) if uri.origin().is_tuple() => uri.origin().ascii_serialization(),
        Ok(uri) if uri.scheme() == "file" => "file://".to_owned(),
        _ => String::new(),
    }
}

/// Gives the shell what [view] asks the user.
pub fn connect(helper: &Rc<Helper>, tile: &str, view: &webkit6::WebView) {
    let ask = {
        let weak = Rc::downgrade(helper);
        let tile = tile.to_owned();
        move |view: &webkit6::WebView, pending: Pending, ask: Ask| -> Option<u64> {
            let helper = weak.upgrade()?;
            let id = helper.asks.hold(&tile, pending);
            helper.send(&Event::Asked {
                tile: tile.clone(),
                id,
                origin: origin(view),
                ask,
            });
            Some(id)
        }
    };
    let withdrawn = {
        let weak = Rc::downgrade(helper);
        let tile = tile.to_owned();
        move |id: u64| {
            if let Some(helper) = weak.upgrade() {
                if helper.asks.take(id).is_some() {
                    helper.send(&Event::AskWithdrawn {
                        tile: tile.clone(),
                        id,
                    });
                }
            }
        }
    };

    view.connect_script_dialog({
        let ask = ask.clone();
        move |view, dialog| {
            let message = dialog.message().map(String::from).unwrap_or_default();
            let question = match dialog.dialog_type() {
                webkit6::ScriptDialogType::Alert => Ask::Alert { message },
                webkit6::ScriptDialogType::Confirm => Ask::Confirm { message },
                webkit6::ScriptDialogType::Prompt => Ask::Prompt {
                    message,
                    text: dialog
                        .prompt_get_default_text()
                        .map(String::from)
                        .unwrap_or_default(),
                },
                webkit6::ScriptDialogType::BeforeUnloadConfirm => Ask::Leave,
                _ => return false,
            };
            ask(view, Pending::Script(dialog.clone()), question).is_some()
        }
    });

    view.connect_permission_request({
        let ask = ask.clone();
        move |view, request| {
            let Some(permission) = permission_name(request) else {
                return false;
            };
            if permission == DISPLAY_CAPTURE {
                // The portal asks what to share.
                request.allow();
                return true;
            }
            ask(
                view,
                Pending::Permission(request.clone()),
                Ask::Permission {
                    permission: permission.to_owned(),
                },
            )
            .is_some()
        }
    });

    view.connect_authenticate({
        let ask = ask.clone();
        let withdrawn = withdrawn.clone();
        move |view, request| {
            // A certificate, or its PIN: WebKit asks it.
            if !matches!(
                request.scheme(),
                webkit6::AuthenticationScheme::Default
                    | webkit6::AuthenticationScheme::HttpBasic
                    | webkit6::AuthenticationScheme::HttpDigest
                    | webkit6::AuthenticationScheme::Ntlm
                    | webkit6::AuthenticationScheme::Negotiate
            ) {
                return false;
            }
            let question = Ask::Auth {
                host: request.host().map(String::from).unwrap_or_default(),
                realm: request.realm().map(String::from).unwrap_or_default(),
                proxy: request.is_for_proxy(),
                retry: request.is_retry(),
                user: request
                    .proposed_credential()
                    .and_then(|mut credential| credential.username())
                    .map(String::from)
                    .unwrap_or_default(),
            };
            let Some(id) = ask(view, Pending::Auth(request.clone()), question) else {
                return false;
            };
            request.connect_cancelled({
                let withdrawn = withdrawn.clone();
                move |_| withdrawn(id)
            });
            true
        }
    });

    view.connect_run_file_chooser({
        let ask = ask.clone();
        move |view, request| {
            ask(
                view,
                Pending::Files(request.clone()),
                Ask::Files {
                    multiple: request.selects_multiple(),
                    filter: request.filter().and_then(|filter| file_filter(&filter)),
                },
            )
            .is_some()
        }
    });

    view.connect_show_option_menu({
        let ask = ask.clone();
        move |view, menu, area| {
            let options = (0..menu.n_items())
                .filter_map(|index| menu.item(index))
                .map(|mut item| SelectOption {
                    label: item.label().map(String::from).unwrap_or_default(),
                    enabled: item.is_enabled(),
                    group: item.is_group_label(),
                    child: item.is_group_child(),
                    selected: item.is_selected(),
                })
                .collect();
            let Some(id) = ask(
                view,
                Pending::Select(menu.clone()),
                Ask::Select {
                    x: area.x(),
                    y: area.y(),
                    width: area.width(),
                    height: area.height(),
                    options,
                },
            ) else {
                return false;
            };
            // The page withdraws its list (it scrolled, or went).
            menu.connect_close({
                let withdrawn = withdrawn.clone();
                move |_| withdrawn(id)
            });
            true
        }
    });

    // Where the page was last pressed: WebKit does not tell where a long press
    // opened the menu.
    let pressed = Rc::new(Cell::new(None::<(f64, f64)>));
    let presses = gtk4::EventControllerLegacy::new();
    presses.set_propagation_phase(gtk4::PropagationPhase::Capture);
    presses.connect_event({
        let pressed = pressed.clone();
        move |controller, event| {
            match event.event_type() {
                gdk::EventType::ButtonPress | gdk::EventType::TouchBegin => {
                    pressed.set(event.position().zip(controller.widget()).and_then(
                        |((x, y), view)| {
                            let root = view.root()?;
                            // The event's point is the surface's.
                            let (left, top) = root.surface_transform();
                            let point =
                                gtk4::graphene::Point::new((x - left) as f32, (y - top) as f32);
                            let point = root.compute_point(&view, &point)?;
                            Some((f64::from(point.x()), f64::from(point.y())))
                        },
                    ));
                }
                // The menu key's opens at the page's corner.
                gdk::EventType::KeyPress => pressed.set(None),
                _ => {}
            }
            glib::Propagation::Proceed
        }
    });
    view.add_controller(presses);

    view.connect_context_menu(move |view, menu, hit| {
        let entries = menu_entries(menu);
        if entries.is_empty() {
            // Nothing the shell has a word for: no menu.
            return true;
        }
        let (x, y) = pressed.get().unwrap_or((8.0, 8.0));
        let text = |value: Option<glib::GString>| value.map(String::from).unwrap_or_default();
        let target = MenuTarget {
            view: view.clone(),
            link: text(hit.link_uri()),
            image: text(hit.image_uri()),
            media: text(hit.media_uri()),
        };
        ask(
            view,
            Pending::Menu(target),
            Ask::Menu {
                x: x as i32,
                y: y as i32,
                entries,
            },
        )
        .is_some()
    });
}

/// A screen or window to share with the page.
const DISPLAY_CAPTURE: &str = "displayCapture";

/// The permission [request] is about, as the shell names it; none for those
/// WebKit answers itself (the pointer's lock, a page's own storage).
fn permission_name(request: &webkit6::PermissionRequest) -> Option<&'static str> {
    if request.is::<webkit6::NotificationPermissionRequest>() {
        return Some("notifications");
    }
    if request.is::<webkit6::GeolocationPermissionRequest>() {
        return Some("geolocation");
    }
    // By name: its type is only bound for WebKitGTK 2.42.
    if request.type_().name() == "WebKitClipboardPermissionRequest" {
        return Some("clipboard");
    }
    let media = request.downcast_ref::<webkit6::UserMediaPermissionRequest>()?;
    Some(
        if webkit6::functions::user_media_permission_is_for_display_device(media) {
            DISPLAY_CAPTURE
        } else {
            match (media.is_for_video_device(), media.is_for_audio_device()) {
                (true, true) => "cameraAndMicrophone",
                (true, false) => "camera",
                _ => "microphone",
            }
        },
    )
}

/// The types a page's file input takes, as the file chooser's portal writes
/// them.
fn file_filter(filter: &gtk4::FileFilter) -> Option<FileFilter> {
    let (name, patterns) = filter.to_gvariant().get::<(String, Vec<(u32, String)>)>()?;
    (!patterns.is_empty()).then(|| FileFilter {
        name,
        patterns: patterns
            .into_iter()
            .map(|(kind, pattern)| FilePattern { kind, pattern })
            .collect(),
    })
}

/// What WebKit's [menu] offers, without the entries the shell has no word
/// for, nor the separators left alone.
fn menu_entries(menu: &webkit6::ContextMenu) -> Vec<MenuEntry> {
    let mut entries: Vec<MenuEntry> = Vec::new();
    for item in menu.items() {
        if item.is_separator() {
            if entries.last().is_some_and(|entry| !entry.is_separator()) {
                entries.push(MenuEntry::separator());
            }
        } else if let Some(action) = menu_action(item.stock_action()) {
            entries.push(MenuEntry {
                action: action.to_owned(),
                enabled: item.gaction().is_none_or(|action| action.is_enabled()),
            });
            // WebKit has no entry for it: after those of the page itself.
            if action == "reload" {
                entries.push(MenuEntry {
                    action: "savePage".to_owned(),
                    enabled: true,
                });
            }
        }
    }
    if entries.last().is_some_and(MenuEntry::is_separator) {
        entries.pop();
    }
    entries
}

fn menu_action(action: webkit6::ContextMenuAction) -> Option<&'static str> {
    use webkit6::ContextMenuAction as Action;
    Some(match action {
        Action::OpenLinkInNewWindow => "openLink",
        Action::CopyLinkToClipboard => "copyLink",
        Action::DownloadLinkToDisk => "saveLink",
        Action::OpenImageInNewWindow => "openImage",
        Action::CopyImageToClipboard => "copyImage",
        Action::CopyImageUrlToClipboard => "copyImageAddress",
        Action::DownloadImageToDisk => "saveImage",
        Action::OpenVideoInNewWindow | Action::OpenAudioInNewWindow => "openMedia",
        Action::CopyVideoLinkToClipboard | Action::CopyAudioLinkToClipboard => "copyMediaAddress",
        Action::DownloadVideoToDisk | Action::DownloadAudioToDisk => "saveMedia",
        Action::MediaPlay => "play",
        Action::MediaPause => "pause",
        Action::MediaMute => "mute",
        Action::ToggleMediaLoop => "loop",
        Action::ToggleMediaControls => "controls",
        Action::EnterVideoFullscreen => "fullscreen",
        Action::GoBack => "back",
        Action::GoForward => "forward",
        Action::Stop => "stop",
        Action::Reload => "reload",
        Action::Cut => "cut",
        Action::Copy => "copy",
        Action::Paste => "paste",
        Action::PasteAsPlainText => "pasteAsPlainText",
        Action::Delete => "delete",
        Action::SelectAll => "selectAll",
        _ => return None,
    })
}

fn run_menu_entry(helper: &Rc<Helper>, tile: &str, target: MenuTarget, action: &str) {
    let MenuTarget {
        view,
        link,
        image,
        media,
    } = target;
    let open = |url: String| {
        if !url.is_empty() {
            helper.send(&Event::NewTileRequested {
                tile: tile.to_owned(),
                url,
            });
        }
    };
    let save = |url: &str| downloads::save_uri(&view, url);
    match action {
        "openLink" => open(link),
        "openImage" => open(image),
        "openMedia" => open(media),
        "saveLink" => save(&link),
        "saveImage" => save(&image),
        "saveMedia" => save(&media),
        "copyLink" => copy_text(&view, link),
        "copyImageAddress" => copy_text(&view, image),
        "copyMediaAddress" => copy_text(&view, media),
        "copyImage" => copy_image(&view, &image),
        "back" => view.go_back(),
        "forward" => view.go_forward(),
        "stop" => view.stop_loading(),
        "reload" => view.reload(),
        "savePage" => downloads::save_page(helper, tile, &view),
        "cut" => edit(&view, "Cut"),
        "copy" => edit(&view, "Copy"),
        "paste" => edit(&view, "Paste"),
        "pasteAsPlainText" => edit(&view, "PasteAsPlainText"),
        "delete" => edit(&view, "Delete"),
        "selectAll" => edit(&view, "SelectAll"),
        _ => {
            if let Some(script) = media_script(action) {
                view.evaluate_javascript(
                    &format!("{{ const media = globalThis.menuMedia; if (media) {{ {script} }} }}"),
                    Some(WORLD),
                    None,
                    None::<&gtk4::gio::Cancellable>,
                    |_| {},
                );
            }
        }
    }
}

fn media_script(action: &str) -> Option<&'static str> {
    Some(match action {
        "play" => "media.play()",
        "pause" => "media.pause()",
        "mute" => "media.muted = !media.muted",
        "loop" => "media.loop = !media.loop",
        "controls" => "media.controls = !media.controls",
        "fullscreen" => "media.webkitEnterFullscreen?.()",
        _ => return None,
    })
}

fn edit(view: &webkit6::WebView, command: &'static str) {
    let view = view.clone();
    glib::timeout_add_local_once(FOCUS_DELAY, move || view.execute_editing_command(command));
}

fn copy_text(view: &webkit6::WebView, text: String) {
    let view = view.clone();
    glib::timeout_add_local_once(FOCUS_DELAY, move || view.clipboard().set_text(&text));
}

/// Marks the download of a picture to copy.
const COPY: &str = "veshell-copy";

/// Whether [download] is of a picture to copy, which names its own place.
pub fn is_copy(download: &webkit6::Download) -> bool {
    unsafe { download.data::<()>(COPY) }.is_some()
}

/// Copies the picture at [url], downloaded as the page would (its cookies),
/// to a file that goes once it is read.
fn copy_image(view: &webkit6::WebView, url: &str) {
    let Some(download) = view.download_uri(url) else {
        return;
    };
    // Asked for its place later, from the main loop.
    unsafe { download.set_data(COPY, ()) };
    let path = std::env::temp_dir().join(format!("veshell-copy-{}", uuid::Uuid::new_v4()));
    download.connect_decide_destination({
        let path = path.clone();
        move |download, _| {
            download.set_destination(path.to_str().unwrap_or_default());
            true
        }
    });
    let view = view.clone();
    download.connect_finished(move |_| {
        if let Ok(texture) = gdk::Texture::from_filename(&path) {
            view.clipboard().set_texture(&texture);
        }
        let _ = std::fs::remove_file(&path);
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_page_of_no_site_has_no_origin() {
        assert_eq!(origin_of("https://a.org/b?c"), "https://a.org");
        assert_eq!(origin_of("http://localhost:80/"), "http://localhost");
        assert_eq!(origin_of("http://localhost:8080/"), "http://localhost:8080");
        assert_eq!(origin_of("file:///tmp/a.html"), "file://");
        for uri in ["", "about:blank", "data:text/html,a"] {
            assert_eq!(origin_of(uri), "");
        }
    }

    #[test]
    fn every_media_entry_has_a_script() {
        for action in ["play", "pause", "mute", "loop", "controls", "fullscreen"] {
            assert!(media_script(action).is_some(), "{action}");
        }
        assert!(media_script("copy").is_none());
    }
}
