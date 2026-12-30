//! The Browser (see `docs/specifications/browser.md`): its pages are shown
//! by a helper process, `veshell browser` ([`helper`]), one WebKitGTK window
//! per page. Those windows are Wayland clients like any other, except that
//! each is the window of a Browser tile: the compositor tags it with its tile
//! as it is created (`MetaWindow::native_tile`), and the shell puts it there
//! without matching it.
//!
//! The compositor starts the helper on the first page, on a Wayland
//! connection it creates itself (so it knows which client the helper is),
//! and drives it over a second socket ([`ipc`]).

pub mod asks;
pub mod content_blocker;
pub mod downloads;
pub mod helper;
pub mod ipc;
pub mod logins;
pub mod memory;
pub mod page_icon;
pub mod sessions;
pub mod tile_session;

use std::collections::{HashMap, VecDeque};
use std::io::Write;
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Child, Command};

use std::sync::Arc;

use serde_json::{json, Value};
use smithay::reexports::calloop::generic::Generic;
use smithay::reexports::calloop::{Interest, Mode, PostAction};
use smithay::reexports::wayland_server::backend::DisconnectReason;
use smithay::reexports::wayland_server::Client;
use smithay::utils::{Logical, Size};
use tracing::{info, warn};

use crate::application_scope;
use crate::backend::Backend;
use crate::meta_window_state::NativeWindow;
use crate::state::State;
use crate::vault::{
    contract::{is_target, Secret},
    manager as vaults,
};
use ipc::{Answer, DownloadState, DownloadStatus, Event, Navigation, PageState, Request, Settings};

/// The app id of the Browser's windows.
pub const APP_ID: &str = "veshell.browser";

/// The environment variable naming the program to run as the helper, with
/// `browser` as its argument; Veshell's own executable by default.
pub const HELPER_ENV: &str = "VESHELL_BROWSER_HELPER";

/// The channel the compositor tells the shell about its pages on; the
/// shell's requests come on the platform channel (`browser_*`).
const CHANNEL: &str = "veshell/browser";

/// The helper, while it runs, and the pages it shows.
#[derive(Default)]
pub struct Browser {
    helper: Option<HelperProcess>,
    /// The pages asked for whose window has not come yet, oldest first: their
    /// tile, its size (the window's first: without it the window would map at
    /// its own size, then be resized to the tile's, and show its first buffer
    /// meanwhile), and whether the page is private.
    awaiting_window: VecDeque<NativeWindow>,
    /// The pages open in the helper, by tile, with what the shell was told.
    pages: HashMap<String, PageState>,
    /// What the pages download, under way, with the tile it is of.
    downloads: HashMap<String, (String, DownloadState)>,
    /// The shell's settings, given to the helper as it starts.
    settings: Settings,
}

struct HelperProcess {
    child: Child,
    client: Client,
    requests: UnixStream,
}

impl Browser {
    /// The page a new toplevel of [client] shows, if [client] is the helper:
    /// the oldest page waiting for its window.
    pub fn page_for_new_window(&mut self) -> Option<NativeWindow> {
        self.awaiting_window.pop_front()
    }

    /// The site whose login [tile]'s page shows, if it shows one.
    pub fn login_origin(&self, tile: &str) -> Option<&str> {
        self.pages
            .get(tile)
            .map(|page| page.login_origin.as_str())
            .filter(|origin| !origin.is_empty())
    }

    /// The site (`https://example.org`) of the page [tile] shows, if it is
    /// one a vault may have accounts for.
    pub fn page_origin(&self, tile: &str) -> Option<String> {
        let uri = url::Url::parse(&self.pages.get(tile)?.uri).ok()?;
        Some(uri.origin().ascii_serialization()).filter(|origin| is_target(origin))
    }

    /// Whether the login [tile]'s page shows asks a one-time code.
    pub fn login_is_code(&self, tile: &str) -> bool {
        self.pages.get(tile).is_some_and(|page| page.login_is_code)
    }
}

/// Opens [tile]'s page on [url], [private] or not, blocking ads or not
/// ([block_ads], while the setting is on), taking third-party cookies or not
/// ([third_party_cookies], while the setting refuses them), or shows the one
/// another page opened under [tile]: its window comes as a new toplevel of the
/// helper, tagged with [tile], at the tile's [size] when given.
pub fn open<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    url: &str,
    private: bool,
    block_ads: bool,
    third_party_cookies: bool,
    size: Option<Size<i32, Logical>>,
) -> Result<(), String> {
    if state.browser.pages.contains_key(tile) {
        return Ok(());
    }
    if state.browser.helper.is_none() {
        start_helper(state)?;
        let settings = state.browser.settings.clone();
        send(state, &Request::Configure { settings })?;
    }
    // A private page leaves nothing on disk, not even its window's last
    // frame, whatever the shell asks.
    state.browser.awaiting_window.push_back(NativeWindow {
        tile: tile.to_owned(),
        size,
        no_preview: private,
    });
    state
        .browser
        .pages
        .insert(tile.to_owned(), PageState::default());
    send(
        state,
        &Request::Open {
            tile: tile.to_owned(),
            url: url.to_owned(),
            private,
            block_ads,
            third_party_cookies,
        },
    )
}

pub fn load<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    url: &str,
) -> Result<(), String> {
    send(
        state,
        &Request::Load {
            tile: tile.to_owned(),
            url: url.to_owned(),
        },
    )
}

pub fn navigate<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    action: Navigation,
) -> Result<(), String> {
    send(
        state,
        &Request::Navigate {
            tile: tile.to_owned(),
            action,
        },
    )
}

/// Whether [tile]'s page blocks ads, while the setting is on; nothing while
/// it is not open, as it is told when it opens.
pub fn block_ads<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    block_ads: bool,
) -> Result<(), String> {
    if !state.browser.pages.contains_key(tile) {
        return Ok(());
    }
    send(
        state,
        &Request::BlockAds {
            tile: tile.to_owned(),
            block_ads,
        },
    )
}

/// Whether [tile]'s page takes third-party cookies, while the setting refuses
/// them; nothing while it is not open, as it is told when it opens.
pub fn third_party_cookies<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    allowed: bool,
) -> Result<(), String> {
    if !state.browser.pages.contains_key(tile) {
        return Ok(());
    }
    send(
        state,
        &Request::ThirdPartyCookies {
            tile: tile.to_owned(),
            allowed,
        },
    )
}

/// Whether [tile] is private: its page, if open, is made again in the session
/// it goes with, and what was kept of a tile that becomes private is removed.
pub fn set_private<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    private: bool,
) -> Result<(), String> {
    for window in &mut state.browser.awaiting_window {
        if window.tile == tile {
            window.no_preview = private;
        }
    }
    for window in state.meta_window_state.meta_windows.values_mut() {
        if window.native_tile.as_deref() == Some(tile) {
            window.no_preview = private;
        }
    }
    if state.browser.pages.contains_key(tile) {
        send(
            state,
            &Request::Private {
                tile: tile.to_owned(),
                private,
            },
        )?;
    }
    if private {
        forget(state, tile)?;
    }
    Ok(())
}

/// The user's [answer] to what a page asked under [id]; moot once the helper
/// is gone, and its pages with it.
pub fn answer<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    id: u64,
    answer: Answer,
) -> Result<(), String> {
    if state.browser.helper.is_none() {
        return Ok(());
    }
    send(state, &Request::Answer { id, answer })
}

/// The user opened a page's notification [id], or dismissed it.
pub fn notification<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    id: u64,
    opened: bool,
) -> Result<(), String> {
    if state.browser.helper.is_none() {
        return Ok(());
    }
    send(state, &Request::Notification { id, opened })
}

/// Cancels the download [id]; moot once it ended.
pub fn cancel_download<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    id: String,
) -> Result<(), String> {
    if !state.browser.downloads.contains_key(&id) {
        return Ok(());
    }
    send(state, &Request::CancelDownload { id })
}

/// Gives a login to [tile]'s page, if it still shows one of [origin];
/// [`vaults::filled`] is told under [id].
pub fn fill_login<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    id: u64,
    tile: &str,
    origin: &str,
    user_name: Secret,
    password: Option<Secret>,
) -> Result<(), String> {
    if state.browser.login_origin(tile) != Some(origin) || state.browser.login_is_code(tile) {
        return Err("the page shows no login of this site".into());
    }
    send(
        state,
        &Request::FillLogin {
            id,
            tile: tile.to_owned(),
            origin: origin.to_owned(),
            user_name,
            password,
        },
    )
}

/// Gives a one-time code to [tile]'s page, if it still asks one for
/// [origin]; [`vaults::filled`] is told under [id].
pub fn fill_code<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    id: u64,
    tile: &str,
    origin: &str,
    code: Secret,
) -> Result<(), String> {
    if state.browser.login_origin(tile) != Some(origin) || !state.browser.login_is_code(tile) {
        return Err("the page asks no code of this site".into());
    }
    send(
        state,
        &Request::FillCode {
            id,
            tile: tile.to_owned(),
            origin: origin.to_owned(),
            code,
        },
    )
}

/// Whether the shell shows its list of accounts below the login field of
/// [tile]'s page; moot once the page is gone.
pub fn login_list<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    shown: bool,
) -> Result<(), String> {
    if !state.browser.pages.contains_key(tile) {
        return Ok(());
    }
    send(
        state,
        &Request::LoginList {
            tile: tile.to_owned(),
            shown,
        },
    )
}

/// Removes [tile]'s back and forward history. The helper does while it runs:
/// it saves the history of a page that closes, which may be under way.
pub fn forget<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
) -> Result<(), String> {
    if state.browser.helper.is_none() {
        sessions::forget(tile);
        return Ok(());
    }
    send(
        state,
        &Request::Forget {
            tile: tile.to_owned(),
        },
    )
}

/// The shell's Browser [settings]: kept for the helper's next start, and
/// given to it now if it runs.
pub fn configure<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    settings: Settings,
) -> Result<(), String> {
    if state.browser.settings == settings {
        return Ok(());
    }
    state.browser.settings = settings.clone();
    if state.browser.helper.is_none() {
        return Ok(());
    }
    send(state, &Request::Configure { settings })
}

/// Closes [tile]'s page: its window, web view and web process go.
pub fn close<BackendData: Backend + 'static>(state: &mut State<BackendData>, tile: &str) {
    // Its window, if still awaited, comes nonetheless: the helper makes one
    // for each page asked for.
    remove_page(state, tile);
    // Even one never shown: a page another opened, whose tile went first.
    let _ = send(
        state,
        &Request::Close {
            tile: tile.to_owned(),
        },
    );
}

/// Forgets [tile]'s page, and fails what it was filling.
fn remove_page<BackendData: Backend + 'static>(state: &mut State<BackendData>, tile: &str) {
    state.browser.pages.remove(tile);
    crate::vault::manager::page_closed(state, tile);
}

fn send<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    request: &Request,
) -> Result<(), String> {
    let helper = state
        .browser
        .helper
        .as_mut()
        .ok_or("the browser is not running")?;
    // It may hold a login: wiped once sent.
    let line = ipc::encode_line(request).map_err(|error| error.to_string())?;
    helper
        .requests
        .write_all(&line)
        .map_err(|error| error.to_string())
}

/// Starts `veshell browser` on a Wayland connection of its own and the
/// requests' socket.
fn start_helper<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
) -> Result<(), String> {
    // Packaging may start it through a wrapper giving it what WebKitGTK reads
    // at run time (GIO modules, GSettings schemas), without the compositor
    // and the applications it starts inheriting them.
    let executable: PathBuf = match std::env::var_os(HELPER_ENV) {
        Some(helper) => helper.into(),
        None => crate::cli::own_executable(),
    };
    let (wayland, helper_wayland) = UnixStream::pair().map_err(|error| error.to_string())?;
    let (requests, helper_requests) = UnixStream::pair().map_err(|error| error.to_string())?;
    let wayland_fd = helper_wayland.as_raw_fd();
    let requests_fd = helper_requests.as_raw_fd();
    let mut command = Command::new(crate::cli::own_executable());
    command
        .args(application_scope::new(APP_ID).arguments())
        .arg(executable)
        .arg(crate::cli::Cli::BROWSER)
        .env("WAYLAND_SOCKET", wayland_fd.to_string())
        .env(ipc::SOCKET_FD_ENV, requests_fd.to_string())
        .env("GDK_BACKEND", "wayland");
    // The two descriptors are the helper's to keep across exec.
    unsafe {
        command.pre_exec(move || {
            for fd in [wayland_fd, requests_fd] {
                let flags = libc::fcntl(fd, libc::F_GETFD);
                if flags < 0 || libc::fcntl(fd, libc::F_SETFD, flags & !libc::FD_CLOEXEC) < 0 {
                    return Err(std::io::Error::last_os_error());
                }
            }
            Ok(())
        });
    }
    let mut child = command
        .spawn()
        .map_err(|error| format!("unable to start the browser: {error}"))?;
    drop(helper_wayland);
    drop(helper_requests);
    info!("Browser helper started, pid {}", child.id());
    // Its client is named once it runs: what it sends meanwhile waits in the
    // socket.
    let identity = crate::ClientState::started(APP_ID, child.id() as i32);
    let client = match state
        .display_handle
        .insert_client(wayland, Arc::new(identity))
    {
        Ok(client) => client,
        Err(error) => {
            let _ = child.kill();
            std::thread::spawn(move || child.wait());
            return Err(error.to_string());
        }
    };

    let events = requests.try_clone().map_err(|error| error.to_string())?;
    events
        .set_nonblocking(true)
        .map_err(|error| error.to_string())?;
    let mut reader = ipc::LineReader::default();
    state
        .loop_handle
        .insert_source(
            Generic::new(events, Interest::READ, Mode::Level),
            move |_, events, state: &mut State<BackendData>| {
                // Only read here.
                let stream = unsafe { events.get_mut() };
                if reader.read(stream) != ipc::Reading::Open {
                    helper_stopped(state);
                    return Ok(PostAction::Remove);
                }
                while let Some(event) = reader.next_message::<Event>() {
                    match event {
                        Ok(event) => handle_event(state, event),
                        Err(error) => warn!("Bad browser event: {error}"),
                    }
                }
                Ok(PostAction::Continue)
            },
        )
        .map_err(|error| error.to_string())?;

    state.browser.helper = Some(HelperProcess {
        child,
        client,
        requests,
    });
    Ok(())
}

/// The helper ended (crashed, or killed): its windows are gone, and every
/// page it showed is reported crashed; reloading one starts it again.
fn helper_stopped<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let Some(mut helper) = state.browser.helper.take() else {
        return;
    };
    warn!("Browser helper stopped");
    state
        .display_handle
        .backend_handle()
        .kill_client(helper.client.id(), DisconnectReason::ConnectionClosed);
    // Reaped once it exits, if it has not yet.
    std::thread::spawn(move || {
        let _ = helper.child.wait();
    });
    state.browser.awaiting_window.clear();
    vaults::helper_stopped(state);
    let pages: Vec<(String, PageState)> = state.browser.pages.drain().collect();
    for (tile, mut page) in pages {
        page.has_crashed = true;
        page.is_loading = false;
        page.is_playing_audio = false;
        page.login_origin.clear();
        page.login_is_code = false;
        notify_page(state, &tile, &page);
    }
    // What it was downloading ends with it.
    let downloads: Vec<_> = state.browser.downloads.drain().collect();
    for (_, (tile, mut download)) in downloads {
        download.status = DownloadStatus::Failed;
        notify_download(state, &tile, &download);
    }
}

fn handle_event<BackendData: Backend + 'static>(state: &mut State<BackendData>, event: Event) {
    match event {
        Event::Page { tile, page } => {
            let Some(known) = state.browser.pages.get_mut(&tile) else {
                return;
            };
            if *known == page {
                return;
            }
            *known = page.clone();
            notify_page(state, &tile, &page);
        }
        Event::AddressRequested { tile } => {
            push(state, "address_requested", json!({ "tileId": tile }));
        }
        Event::Closed { tile } => {
            remove_page(state, &tile);
            push(state, "page_closed", json!({ "tileId": tile }));
        }
        Event::PageOpened { tile, opened, url } => push(
            state,
            "page_opened",
            json!({ "tileId": tile, "openedTileId": opened, "url": url }),
        ),
        Event::NewTileRequested { tile, url } => {
            push(
                state,
                "new_tile_requested",
                json!({ "tileId": tile, "url": url }),
            );
        }
        Event::Asked {
            tile,
            id,
            origin,
            ask,
        } => push(
            state,
            "asked",
            json!({ "tileId": tile, "id": id, "origin": origin, "ask": ask }),
        ),
        Event::AskWithdrawn { tile, id } => {
            push(state, "ask_withdrawn", json!({ "tileId": tile, "id": id }));
        }
        Event::Notified {
            tile,
            id,
            origin,
            title,
            body,
        } => push(
            state,
            "notified",
            json!({ "tileId": tile, "id": id, "origin": origin, "title": title, "body": body }),
        ),
        Event::Download { tile, download } => {
            notify_download(state, &tile, &download);
            if download.status == DownloadStatus::Running {
                state
                    .browser
                    .downloads
                    .insert(download.id.clone(), (tile, download));
            } else {
                state.browser.downloads.remove(&download.id);
            }
        }
        Event::LoginFilled { id, filled } => vaults::filled(state, id, filled),
        Event::LoginField { tile, field } => {
            push(
                state,
                "login_field",
                json!({ "tileId": tile, "field": field }),
            );
        }
        Event::LoginKey { tile, key } => {
            push(state, "login_key", json!({ "tileId": tile, "key": key }));
        }
        Event::NotificationClosed { tile, id } => push(
            state,
            "notification_closed",
            json!({ "tileId": tile, "id": id }),
        ),
    }
}

fn notify_page<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    page: &PageState,
) {
    push(
        state,
        "page_changed",
        json!({ "tileId": tile, "page": page }),
    );
}

fn notify_download<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    tile: &str,
    download: &DownloadState,
) {
    push(
        state,
        "download_changed",
        json!({ "tileId": tile, "download": download }),
    );
}

fn push<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    method: &str,
    payload: Value,
) {
    if let Some(engine) = state.flutter_engine.as_ref() {
        engine.invoke_json(CHANNEL, method, payload);
    }
}
