//! The Browser's helper (`veshell browser`): each page is a WebKitGTK view
//! filling an undecorated GTK window, a Wayland client of the compositor that
//! started it. The shell draws everything around the page; GTK only carries
//! the window, its input and its popups.
//!
//! The compositor drives it over the socket it inherits ([`ipc`]); the helper
//! ends when that socket closes.

use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::io::Write;
use std::os::fd::{AsRawFd, FromRawFd, RawFd};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::rc::Rc;

use gtk4::prelude::*;
use gtk4::{gdk, glib};
use webkit6::prelude::*;

use super::asks::{self, Asks};
use super::content_blocker::{ContentBlocker, PageBlocker};
use super::downloads::{self, Downloads};
use super::ipc::{self, CookiePolicy, Event, Navigation, PageState, Request, Settings};
use super::logins::{self, LoginState};
use super::memory;
use super::page_icon::{self, IconLink, PageIcons};
use super::sessions;
use super::tile_session::{self, TileSession};
use crate::private_files;

/// A page: its window and its web view.
struct Page {
    window: gtk4::Window,
    view: webkit6::WebView,
    /// The address it was opened on.
    url: String,
    private: bool,
    blocker: Rc<PageBlocker>,
    /// Its session, when it is allowed third-party cookies: its tile's, or
    /// that of the page that opened it.
    own_session: Option<Rc<TileSession>>,
    has_crashed: Rc<RefCell<bool>>,
    /// The page has started to draw (its first load committed): its window
    /// is white where the page draws nothing, as the web expects.
    drawn: Rc<std::cell::Cell<bool>>,
    favicon: Rc<RefCell<String>>,
    /// A private page's icon, which has no file ([`PageState::favicon_data`]).
    favicon_data: Rc<RefCell<String>>,
    meta: Rc<RefCell<PageMeta>>,
    login: LoginState,
}

/// What a loaded page says of itself (see [`PageState`]).
#[derive(Default, Clone, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct PageMeta {
    site_name: String,
    description: String,
    excerpt: String,
    /// The icons the page names, and its web app manifest's address: where
    /// its large icon is looked for.
    icons: Vec<IconLink>,
    manifest: String,
    /// Its large icon, once fetched ([`PageIcons`]).
    #[serde(skip)]
    icon: String,
    /// The favicon the page changed to after WebKit read its own, once
    /// fetched ([`ICON_CHANGE_SCRIPT`]).
    #[serde(skip)]
    changed_favicon: String,
    /// The page changed its icon after it was parsed: WebKit's may be older.
    icon_changed: bool,
}

/// Reads [`PageMeta`] from the page, in a world of its own (the page's
/// scripts cannot change what it sees).
const PAGE_META_SCRIPT: &str = r#"(() => {
  const meta = (selector) => document.querySelector(selector)?.content?.trim() || '';
  const tag = (name) =>
    meta(`meta[property="${name}"]`) || meta(`meta[name="${name}"]`);
  const root = document.querySelector('article, main, [role=main]') || document.body;
  let excerpt = '';
  for (const paragraph of root ? root.querySelectorAll('p') : []) {
    const text = (paragraph.innerText || '').replace(/\s+/g, ' ').trim();
    if (text.length >= 80) {
      excerpt = text.length > 400 ? text.slice(0, 400).trimEnd() + '…' : text;
      break;
    }
  }
  const icons = [...document.querySelectorAll('link[rel][href]')]
    .filter((link) => /(^|\s)(icon|apple-touch-icon(-precomposed)?)(\s|$)/i.test(link.rel))
    .map((link) => ({
      url: link.href,
      sizes: link.getAttribute('sizes') || '',
      type: link.type || '',
      rel: link.rel.toLowerCase(),
    }));
  return JSON.stringify({
    icons,
    manifest: document.querySelector('link[rel~="manifest"][href]')?.href || '',
    siteName: tag('og:site_name') || tag('application-name'),
    description: tag('og:description') || tag('description') || tag('twitter:description'),
    excerpt,
    iconChanged: globalThis.iconChange?.ever || false,
  });
})()"#;

/// Answers once the page has changed an icon it names, now or since it was last
/// asked, in the same world: WebKit reads the page's icon once a load, and a
/// site may change it after (GitHub names its light theme's, then a script
/// puts the dark theme's in its place).
const ICON_CHANGE_SCRIPT: &str = r#"
  const pause = (delay) => new Promise((done) => setTimeout(done, delay));
  if (!globalThis.iconChange) {
    const change = globalThis.iconChange = { seen: false, ever: false, wake: null };
    while (!document.head) await pause(20);
    const isIcon = (node) =>
      node instanceof HTMLLinkElement && /(^|\s)icon(\s|$)/i.test(node.rel);
    new MutationObserver((records) => {
      // Those added while the page is parsed are the ones WebKit reads.
      if (records.some((record) => record.type === 'attributes'
        ? isIcon(record.target)
        : document.readyState !== 'loading' && [...record.addedNodes].some(isIcon))) {
        change.seen = change.ever = true;
        change.wake?.();
      }
    }).observe(document.head, {
      childList: true, subtree: true, attributes: true, attributeFilter: ['href', 'rel'],
    });
  }
  const change = globalThis.iconChange;
  if (!change.seen) await new Promise((done) => { change.wake = done; });
  // A page changes its several icons together.
  await pause(200);
  change.seen = false;
  change.wake = null;
"#;

/// The helper's state, on GTK's thread.
pub struct Helper {
    pages: RefCell<HashMap<String, Page>>,
    /// The pages' context ([`memory::context`]).
    context: webkit6::WebContext,
    /// The pages' session ([`session`]).
    session: webkit6::NetworkSession,
    /// The pages' content: the content blocker's rules.
    blocker: Rc<ContentBlocker>,
    /// What the pages ask the user, until the shell answers.
    pub asks: Asks,
    /// What the pages download, until it ends.
    pub downloads: Downloads,
    /// The pages' notifications, until they close, by tile.
    notifications: RefCell<HashMap<u64, (String, webkit6::Notification)>>,
    /// The pages' large icons, fetched once per address.
    icons: Rc<PageIcons>,
    /// The private pages' session, in memory, while one is open.
    private_session: RefCell<Option<webkit6::NetworkSession>>,
    events: RefCell<UnixStream>,
    main_loop: glib::MainLoop,
    /// The tiles of the pages other pages opened, until the shell shows them
    /// ([`Event::PageOpened`]).
    opened: RefCell<HashSet<String>>,
    /// The tiles whose session goes once no page is in it
    /// ([`Helper::clear_forgotten`]).
    forgotten: RefCell<HashSet<String>>,
    /// The shell's settings, as last given.
    settings: RefCell<Settings>,
    /// The windows' background, the shell's surface color.
    css: gtk4::CssProvider,
}

/// Runs the helper; answers its exit status.
pub fn run() -> i32 {
    let Some(socket) = std::env::var(ipc::SOCKET_FD_ENV)
        .ok()
        .and_then(|fd| fd.parse::<RawFd>().ok())
    else {
        eprintln!("veshell browser is started by the compositor");
        return 1;
    };
    // Inherited from the compositor, ours alone: WebKit's processes must not
    // inherit it in turn, or the compositor would not see the helper end.
    unsafe {
        let flags = libc::fcntl(socket, libc::F_GETFD);
        if flags >= 0 {
            libc::fcntl(socket, libc::F_SETFD, flags | libc::FD_CLOEXEC);
        }
    }
    let socket = unsafe { UnixStream::from_raw_fd(socket) };
    if let Err(error) = gtk4::init() {
        eprintln!("veshell browser: {error}");
        return 1;
    }
    set_font_dpi();
    // What the pages' media players call themselves.
    glib::set_application_name("Web");
    let Ok(events) = socket.try_clone() else {
        return 1;
    };
    let context = memory::context();
    let helper = Rc::new(Helper {
        pages: RefCell::new(HashMap::new()),
        session: session(),
        blocker: ContentBlocker::new(),
        context,
        asks: Asks::default(),
        downloads: Downloads::default(),
        notifications: RefCell::new(HashMap::new()),
        icons: Rc::new(PageIcons::new()),
        private_session: RefCell::new(None),
        events: RefCell::new(events),
        main_loop: glib::MainLoop::new(None, false),
        opened: RefCell::default(),
        forgotten: RefCell::default(),
        settings: RefCell::new(Settings::default()),
        css: gtk4::CssProvider::new(),
    });
    follow_permissions(&helper);
    downloads::save(&helper, &helper.session);
    if let Some(display) = gdk::Display::default() {
        gtk4::style_context_add_provider_for_display(
            &display,
            &helper.css,
            gtk4::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );
    }
    listen(&helper, socket);
    helper.main_loop.run();
    for tile in helper.forgotten.borrow().iter() {
        tile_session::forget(tile);
    }
    0
}

/// Where no settings source gives GTK a font resolution, GTK takes 96, but
/// WebKit works out the monitor's from its physical size and zooms the pages
/// by it: endlessly, to a blank page, on an output that says it is 0 mm wide
/// (nested, virtual, some projectors). Tells WebKit GTK's.
fn set_font_dpi() {
    if let Some(settings) = gtk4::Settings::default() {
        if settings.gtk_xft_dpi() <= 0 {
            settings.set_gtk_xft_dpi(96 * 1024);
        }
    }
}

/// Reads the compositor's requests as they come; the helper quits when the
/// compositor closes the socket.
fn listen(helper: &Rc<Helper>, mut socket: UnixStream) {
    let _ = socket.set_nonblocking(true);
    let fd = socket.as_raw_fd();
    let helper = helper.clone();
    let mut reader = ipc::LineReader::default();
    glib::unix_fd_add_local(
        fd,
        glib::IOCondition::IN | glib::IOCondition::HUP | glib::IOCondition::ERR,
        move |_, _| {
            match reader.read(&mut socket) {
                ipc::Reading::Open => {}
                ipc::Reading::Ended => {
                    let tiles: Vec<String> = helper.pages.borrow().keys().cloned().collect();
                    for tile in tiles {
                        helper.save_session(&tile);
                    }
                    helper.main_loop.quit();
                    return glib::ControlFlow::Break;
                }
                ipc::Reading::Failed => {
                    helper.main_loop.quit();
                    return glib::ControlFlow::Break;
                }
            }
            while let Some(request) = reader.next_message::<Request>() {
                match request {
                    Ok(request) => handle(&helper, request),
                    // Without the error's text: it may quote a login.
                    Err(error) => {
                        eprintln!("veshell browser: bad request: {:?}", error.classify())
                    }
                }
            }
            glib::ControlFlow::Continue
        },
    );
}

fn handle(helper: &Rc<Helper>, request: Request) {
    match request {
        Request::Open {
            tile,
            url,
            private,
            block_ads,
            third_party_cookies,
        } => {
            open(helper, tile, &url, private, block_ads, third_party_cookies);
        }
        Request::Load { tile, url } => {
            if let Some(page) = helper.pages.borrow().get(&tile) {
                *page.has_crashed.borrow_mut() = false;
                page.view.load_uri(&url);
            }
        }
        Request::Navigate { tile, action } => {
            if let Some(page) = helper.pages.borrow().get(&tile) {
                if action == Navigation::Save {
                    downloads::save_page(helper, &tile, &page.view);
                } else {
                    navigate(page, action);
                }
            }
        }
        Request::BlockAds { tile, block_ads } => self::block_ads(helper, &tile, block_ads),
        Request::ThirdPartyCookies { tile, allowed } => {
            allow_third_party_cookies(helper, &tile, allowed)
        }
        Request::Private { tile, private } => set_private(helper, &tile, private),
        Request::Answer { id, answer } => helper.asks.answer(helper, id, &answer),
        Request::Notification { id, opened } => {
            let notification = helper
                .notifications
                .borrow()
                .get(&id)
                .map(|(_, notification)| notification.clone());
            if let Some(notification) = notification {
                if opened {
                    notification.clicked();
                }
                notification.close();
            }
        }
        Request::CancelDownload { id } => helper.downloads.cancel(&id),
        Request::FillLogin {
            id,
            tile,
            origin,
            user_name,
            password,
        } => {
            let view = helper
                .pages
                .borrow()
                .get(&tile)
                .map(|page| page.view.clone());
            let weak = Rc::downgrade(helper);
            let done = move |filled| {
                if let Some(helper) = weak.upgrade() {
                    helper.send(&Event::LoginFilled { id, filled });
                }
            };
            match view {
                Some(view) => logins::fill(&view, &origin, &user_name, password.as_ref(), done),
                None => done(false),
            }
        }
        Request::FillCode {
            id,
            tile,
            origin,
            code,
        } => {
            let view = helper
                .pages
                .borrow()
                .get(&tile)
                .map(|page| page.view.clone());
            let weak = Rc::downgrade(helper);
            let done = move |filled| {
                if let Some(helper) = weak.upgrade() {
                    helper.send(&Event::LoginFilled { id, filled });
                }
            };
            match view {
                Some(view) => logins::fill_code(&view, &origin, &code, done),
                None => done(false),
            }
        }
        Request::LoginList { tile, shown } => {
            if let Some(page) = helper.pages.borrow().get(&tile) {
                logins::set_list(&page.view, shown);
            }
        }
        Request::Forget { tile } => {
            sessions::forget_history(&tile);
            helper.forgotten.borrow_mut().insert(tile);
            helper.clear_forgotten();
        }
        Request::Close { tile } => {
            helper.opened.borrow_mut().remove(&tile);
            helper.close(&tile);
        }
        Request::Configure { settings } => {
            helper.blocker.set_enabled(settings.block_ads);
            follow_appearance(helper, &settings);
            *helper.settings.borrow_mut() = settings;
            helper.follow_cookies();
        }
    }
}

/// The pages' session, kept in Veshell's data and cache, in folders of the
/// Browser's own (`browser/`), so that sign-ins outlive the helper.
fn session() -> webkit6::NetworkSession {
    let [data, cache] = [
        private_files::data_directory(),
        private_files::cache_directory(),
    ]
    .map(|directory| directory.unwrap_or_default().join("browser"));
    let session = session_in(&data, &cache);
    set_cookie_policy(&session, CookiePolicy::default());
    session
}

/// A session kept in [data] and [cache]: its cookies (`cookies.sqlite`),
/// storage, and cache. WebKit's default session keeps no cookies, and shares
/// its folders with any WebKitGTK application.
fn session_in(data: &Path, cache: &Path) -> webkit6::NetworkSession {
    let session = webkit6::NetworkSession::new(data.to_str(), cache.to_str());
    if let (Some(cookies), Some(path)) = (
        session.cookie_manager(),
        data.join("cookies.sqlite").to_str(),
    ) {
        // WebKit creates the file, not its folders.
        let _ = std::fs::create_dir_all(data);
        cookies.set_persistent_storage(path, webkit6::CookiePersistentStorage::Sqlite);
    }
    read_favicons(&session);
    // The servers' passwords are kept for the session only: looking for one in
    // the keyring first would hold each question back, for long without one.
    session.set_persistent_credential_storage_enabled(false);
    session
}

/// [session]'s pages give their icons, which the shell draws as their tiles'
/// logos.
fn read_favicons(session: &webkit6::NetworkSession) {
    if let Some(data) = session.website_data_manager() {
        data.set_favicons_enabled(true);
    }
}

/// A session in memory, which goes with its last page.
fn ephemeral_session() -> webkit6::NetworkSession {
    let session = webkit6::NetworkSession::new_ephemeral();
    read_favicons(&session);
    session
}

/// The policy of a tile allowed third-party cookies: only a setting that
/// refuses every cookie refuses them.
fn own_cookie_policy(setting: CookiePolicy) -> CookiePolicy {
    match setting {
        CookiePolicy::None => CookiePolicy::None,
        CookiePolicy::All | CookiePolicy::NoThirdParty => CookiePolicy::All,
    }
}

/// Follows the shell's look: its color scheme, which the pages are told, and
/// its surface color, which a page's window shows until the page draws.
fn follow_appearance(helper: &Helper, settings: &Settings) {
    if let Some(gtk_settings) = gtk4::Settings::default() {
        // WebKitGTK answers `prefers-color-scheme` from it.
        gtk_settings.set_gtk_application_prefer_dark_theme(settings.dark);
    }
    let background = background_color(settings);
    #[allow(deprecated)]
    helper.css.load_from_data(&match background {
        Some(color) => format!("window {{ background-color: {color}; }}"),
        None => String::new(),
    });
    for page in helper.pages.borrow().values() {
        if !page.drawn.get() {
            page.view
                .set_background_color(&background.unwrap_or(gdk::RGBA::WHITE));
        }
    }
}

/// The color a page's window shows until the page draws, if the shell gave
/// one.
fn background_color(settings: &Settings) -> Option<gdk::RGBA> {
    gdk::RGBA::parse(settings.background.as_str()).ok()
}

/// Which cookies [session]'s pages accept.
fn set_cookie_policy(session: &webkit6::NetworkSession, policy: CookiePolicy) {
    if let Some(cookies) = session.cookie_manager() {
        cookies.set_accept_policy(match policy {
            CookiePolicy::All => webkit6::CookieAcceptPolicy::Always,
            CookiePolicy::NoThirdParty => webkit6::CookieAcceptPolicy::NoThirdParty,
            CookiePolicy::None => webkit6::CookieAcceptPolicy::Never,
        });
    }
}

fn navigate(page: &Page, action: Navigation) {
    match action {
        Navigation::Back => page.view.go_back(),
        Navigation::Forward => page.view.go_forward(),
        Navigation::Reload => {
            *page.has_crashed.borrow_mut() = false;
            page.view.reload();
        }
        Navigation::Stop => page.view.stop_loading(),
        Navigation::Save => {}
    }
}

/// Tells the pages what the user already answered to their sites, so that
/// they know without asking (`Notification.permission`,
/// `navigator.permissions`).
fn follow_permissions(helper: &Rc<Helper>) {
    let weak = Rc::downgrade(helper);
    helper
        .context
        .connect_initialize_notification_permissions(move |context| {
            let Some(helper) = weak.upgrade() else {
                return;
            };
            let settings = helper.settings.borrow();
            let origins = |allowed: bool| -> Vec<webkit6::SecurityOrigin> {
                settings
                    .permissions
                    .iter()
                    .filter(|(_, answers)| answers.get("notifications") == Some(&allowed))
                    .map(|(origin, _)| webkit6::SecurityOrigin::for_uri(origin))
                    .collect()
            };
            let (allowed, denied) = (origins(true), origins(false));
            context.initialize_notification_permissions(
                &allowed.iter().collect::<Vec<_>>(),
                &denied.iter().collect::<Vec<_>>(),
            );
        });
}

/// The state of permission [name] for [origin], as the user answered it.
fn permission_state(settings: &Settings, origin: &str, name: &str) -> webkit6::PermissionState {
    match settings
        .permissions
        .get(origin)
        .and_then(|answers| answers.get(name))
    {
        Some(true) => webkit6::PermissionState::Granted,
        Some(false) => webkit6::PermissionState::Denied,
        None => webkit6::PermissionState::Prompt,
    }
}

/// What the names of the pages' media players start with on the session bus,
/// after `org.mpris.MediaPlayer2.`: in its sandbox, WebKit names an
/// application after its executable.
fn media_player_name() -> &'static str {
    static NAME: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    NAME.get_or_init(|| {
        std::env::current_exe()
            .ok()
            .and_then(|path| {
                glib::compute_checksum_for_string(glib::ChecksumType::Sha256, path.to_str()?)
            })
            .map(|hash| format!("org.webkit.app-{hash}"))
            .unwrap_or_default()
    })
}

impl Helper {
    /// [tile]'s web view, which another may replace
    /// ([`allow_third_party_cookies`]).
    fn view(&self, tile: &str) -> Option<webkit6::WebView> {
        self.pages.borrow().get(tile).map(|page| page.view.clone())
    }

    /// Whether every download asks where to save it.
    pub fn asks_download_location(&self) -> bool {
        self.settings.borrow().ask_download_location
    }

    /// [tile]'s page goes: its history is saved, what it asked is withdrawn,
    /// its notifications close.
    fn leave(self: &Rc<Self>, tile: &str) {
        self.save_session(tile);
        if let Some(own) = self
            .pages
            .borrow()
            .get(tile)
            .and_then(|page| page.own_session.as_ref())
        {
            own.finish(tile);
        }
        self.asks.withdraw(self, tile);
        let notifications: Vec<webkit6::Notification> = self
            .notifications
            .borrow()
            .values()
            .filter(|(owner, _)| owner == tile)
            .map(|(_, notification)| notification.clone())
            .collect();
        for notification in notifications {
            notification.close();
        }
    }

    /// [tile]'s page closes, with its window: whether there was one.
    fn close(self: &Rc<Self>, tile: &str) -> bool {
        self.leave(tile);
        let page = self.pages.borrow_mut().remove(tile);
        self.forget_private_session();
        if let Some(page) = &page {
            page.window.destroy();
        }
        let was_open = page.is_some();
        drop(page);
        self.clear_forgotten();
        was_open
    }

    /// Removes the sessions of the tiles to forget, but for those a page is
    /// still in: one the tile opened, taken out to a tile of its own.
    fn clear_forgotten(self: &Rc<Self>) {
        let tiles: Vec<String> = self
            .forgotten
            .borrow()
            .iter()
            .filter(|tile| self.own_session(tile, false).is_none())
            .cloned()
            .collect();
        for tile in tiles {
            self.forgotten.borrow_mut().remove(&tile);
            tile_session::forget(&tile);
            // Again once WebKit is done with the session of the page that
            // just closed.
            let weak = Rc::downgrade(self);
            glib::timeout_add_local_once(std::time::Duration::from_secs(2), move || {
                if weak
                    .upgrade()
                    .is_some_and(|helper| helper.own_session(&tile, false).is_none())
                {
                    tile_session::forget(&tile);
                }
            });
        }
    }

    /// [tile]'s page closes on its own, as the shell is told.
    fn close_itself(self: &Rc<Self>, tile: &str) {
        if self.close(tile) {
            self.send(&Event::Closed {
                tile: tile.to_owned(),
            });
        }
    }

    /// Saves the back and forward history of [tile]'s page, unless it is
    /// private.
    fn save_session(&self, tile: &str) {
        let session = self
            .pages
            .borrow()
            .get(tile)
            .filter(|page| !page.private)
            .and_then(|page| page.view.session_state())
            .and_then(|state| state.serialize());
        if let Some(session) = session {
            sessions::save(tile, &session);
        }
    }

    pub fn send(&self, event: &Event) {
        let Ok(line) = ipc::encode_line(event) else {
            return;
        };
        // The compositor going away ends the helper through the read side.
        let _ = self.events.borrow_mut().write_all(&line);
    }

    /// The private pages' session: made for the first, dropped with the
    /// last ([`Self::forget_private_session`]), its data with it.
    fn private_session(self: &Rc<Self>) -> webkit6::NetworkSession {
        self.private_session
            .borrow_mut()
            .get_or_insert_with(|| {
                let session = ephemeral_session();
                set_cookie_policy(&session, self.settings.borrow().cookies);
                downloads::save(self, &session);
                session
            })
            .clone()
    }

    fn forget_private_session(&self) {
        if !self.pages.borrow().values().any(|page| page.private) {
            self.private_session.borrow_mut().take();
        }
    }

    /// The sessions follow the cookie setting.
    fn follow_cookies(&self) {
        let setting = self.settings.borrow().cookies;
        set_cookie_policy(&self.session, setting);
        if let Some(session) = self.private_session.borrow().as_ref() {
            set_cookie_policy(session, setting);
        }
        for page in self.pages.borrow().values() {
            if let Some(own) = &page.own_session {
                set_cookie_policy(own.session(), own_cookie_policy(setting));
            }
        }
    }

    /// The session kept for [tile], [private] or not, while a page is in it:
    /// its own, or one it opened.
    fn own_session(&self, tile: &str, private: bool) -> Option<Rc<TileSession>> {
        self.pages
            .borrow()
            .values()
            .filter_map(|page| page.own_session.clone())
            .find(|own| own.owner() == tile && own.session().is_ephemeral() == private)
    }

    /// The session of [tile]'s page alone, which takes third-party cookies: a
    /// private one leaves nothing on disk, as the others.
    fn tile_session(self: &Rc<Self>, tile: &str, private: bool) -> Option<Rc<TileSession>> {
        if let Some(own) = self.own_session(tile, private) {
            return Some(own);
        }
        let directories = (!private).then(|| tile_session::directories(tile));
        let (session, shared, directory) = match directories {
            Some(directories) => {
                let (data, cache) = directories?;
                // Its cookies are the user's alone.
                if let Err(error) = private_files::create_private_directory(&data) {
                    eprintln!("veshell browser: a tile's session: {error}");
                }
                (session_in(&data, &cache), self.session.clone(), Some(data))
            }
            None => (ephemeral_session(), self.private_session(), None),
        };
        set_cookie_policy(&session, own_cookie_policy(self.settings.borrow().cookies));
        downloads::save(self, &session);
        TileSession::new(tile, session, &shared, directory.as_deref()).map(Rc::new)
    }

    fn report(&self, tile: &str) {
        let pages = self.pages.borrow();
        let Some(page) = pages.get(tile) else {
            return;
        };
        let view = &page.view;
        let meta = page.meta.borrow().clone();
        let state = PageState {
            uri: view.uri().map(String::from).unwrap_or_default(),
            title: view.title().map(String::from).unwrap_or_default(),
            progress: view.estimated_load_progress(),
            is_loading: view.is_loading(),
            can_go_back: view.can_go_back(),
            can_go_forward: view.can_go_forward(),
            has_crashed: *page.has_crashed.borrow(),
            // WebKit reads no SVG favicon: a site with nothing else has its
            // large icon.
            favicon: [&meta.changed_favicon, &*page.favicon.borrow()]
                .into_iter()
                .find(|favicon| !favicon.is_empty())
                .unwrap_or(&meta.icon)
                .clone(),
            favicon_data: page.favicon_data.borrow().clone(),
            site_name: meta.site_name,
            description: meta.description,
            excerpt: meta.excerpt,
            icon: meta.icon,
            is_playing_audio: view.is_playing_audio(),
            player: media_player_name().to_owned(),
            login_origin: page.login.borrow().origin.clone(),
            login_is_code: page.login.borrow().is_code,
        };
        drop(pages);
        self.send(&Event::Page {
            tile: tile.to_owned(),
            page: state,
        });
    }
}

/// What a tile's page starts from.
enum Start {
    /// Its address.
    Address {
        /// Whether it blocks ads, while the setting is on.
        block_ads: bool,
        /// Its session, if it takes third-party cookies while the setting
        /// refuses them ([`Page::own_session`]).
        own_session: Option<Rc<TileSession>>,
        /// The back and forward history it had, if any.
        history: Option<Vec<u8>>,
    },
    /// The page that opened it, which loads it: they share their process,
    /// their session ([`Page::own_session`]), their scripts and filters
    /// (WebKit gives it those of its opener, whatever it is made with), and
    /// `window.opener`.
    Opener {
        view: webkit6::WebView,
        blocker: Rc<PageBlocker>,
        own_session: Option<Rc<TileSession>>,
    },
}

/// Opens [tile]'s page on [url] in a window of its own, or shows the one
/// another page opened. The window is created now, before any other request is
/// read: the compositor pairs the helper's toplevels with its pages in the
/// order it asked for them.
fn open(
    helper: &Rc<Helper>,
    tile: String,
    url: &str,
    private: bool,
    block_ads: bool,
    third_party_cookies: bool,
) {
    let was_opened = helper.opened.borrow_mut().remove(&tile);
    let window = helper
        .pages
        .borrow()
        .get(&tile)
        .map(|page| page.window.clone());
    if let Some(window) = window {
        if was_opened {
            window.present();
            helper.report(&tile);
        }
        return;
    }
    if was_opened {
        // It closed meanwhile. Its window still comes, and goes: the next one
        // would be taken for it.
        let window = gtk4::Window::builder().decorated(false).build();
        window.present();
        window.destroy();
        return;
    }
    let window = page_window(helper, &tile, url);
    let history = (!private).then(|| sessions::load(&tile)).flatten();
    let own_session = third_party_cookies
        .then(|| helper.tile_session(&tile, private))
        .flatten();
    show_page(
        helper,
        tile,
        &window,
        url,
        private,
        Start::Address {
            block_ads,
            own_session,
            history,
        },
    );
    window.present();
}

/// The window of [tile]'s page.
fn page_window(helper: &Rc<Helper>, tile: &str, title: &str) -> gtk4::Window {
    let window = gtk4::Window::builder()
        .decorated(false)
        .title(title)
        .build();
    add_shortcuts(helper, tile, &window);
    window.connect_close_request({
        let weak = Rc::downgrade(helper);
        let tile = tile.to_owned();
        move |_| {
            // Closed by the compositor's xdg close, not by a request: the
            // page goes with its window.
            if let Some(helper) = weak.upgrade() {
                helper.close_itself(&tile);
            }
            glib::Propagation::Proceed
        }
    });
    window
}

/// Whether [tile]'s page takes third-party cookies, in a session of its own:
/// WebKit gives a web view its session as it is made.
fn allow_third_party_cookies(helper: &Rc<Helper>, tile: &str, allowed: bool) {
    let block_ads = match helper.pages.borrow().get(tile) {
        Some(page) if page.own_session.is_some() != allowed => page.blocker.blocks(),
        _ => return,
    };
    replace_page(helper, tile, block_ads, None, |helper, page| {
        allowed
            .then(|| helper.tile_session(tile, page.private))
            .flatten()
    });
}

/// Whether [tile]'s page is private: it loads again in the other session, and
/// a page that is private no more takes nothing of what it was.
fn set_private(helper: &Rc<Helper>, tile: &str, private: bool) {
    let block_ads = match helper.pages.borrow().get(tile) {
        Some(page) if page.private != private => page.blocker.blocks(),
        _ => return,
    };
    replace_page(helper, tile, block_ads, Some(private), |helper, page| {
        page.own_session
            .is_some()
            .then(|| helper.tile_session(tile, private))
            .flatten()
    });
}

/// Whether [tile]'s page blocks ads, from its next load, which is now.
fn block_ads(helper: &Rc<Helper>, tile: &str, blocks: bool) {
    {
        let pages = helper.pages.borrow();
        let Some(page) = pages.get(tile) else {
            return;
        };
        let is_shared = pages
            .iter()
            .any(|(other, shown)| other != tile && Rc::ptr_eq(&shown.blocker, &page.blocker));
        if !is_shared {
            helper.blocker.set_page_blocks(&page.blocker, blocks);
            navigate(page, Navigation::Reload);
            return;
        }
    }
    // The others keep theirs.
    replace_page(helper, tile, blocks, None, |_, page| {
        page.own_session.clone()
    });
}

/// Puts another web view in place of [tile]'s, in its window, on the same page,
/// with the same history: one that blocks ads or not ([block_ads]), in the
/// session [own_session] gives for the page that goes, [private] or not when it
/// changes. The pages it opened, or that opened it, answer to it no more.
fn replace_page(
    helper: &Rc<Helper>,
    tile: &str,
    block_ads: bool,
    private: Option<bool>,
    own_session: impl FnOnce(&Rc<Helper>, &Page) -> Option<Rc<TileSession>>,
) {
    helper.leave(tile);
    let Some(page) = helper.pages.borrow_mut().remove(tile) else {
        return;
    };
    // Its dialogs answer to the page that goes.
    for dialog in gtk4::Window::list_toplevels() {
        if let Ok(dialog) = dialog.downcast::<gtk4::Window>() {
            if dialog.transient_for().as_ref() == Some(&page.window) {
                dialog.destroy();
            }
        }
    }
    let url = page
        .view
        .uri()
        .map(String::from)
        .filter(|url| !url.is_empty())
        .unwrap_or_else(|| page.url.clone());
    // A history made in private would be saved with the page it goes on with.
    let private = private.unwrap_or(page.private);
    let history = (private || !page.private)
        .then(|| page.view.session_state())
        .flatten()
        .and_then(|state| state.serialize())
        .map(|state| state.to_vec());
    let own_session = own_session(helper, &page);
    show_page(
        helper,
        tile.to_owned(),
        &page.window,
        &url,
        private,
        Start::Address {
            block_ads,
            own_session,
            history,
        },
    );
    drop(page);
    helper.forget_private_session();
    helper.clear_forgotten();
}

/// Makes [tile]'s page, on [url], in its [window], in place of the page it
/// showed, if any.
fn show_page(
    helper: &Rc<Helper>,
    tile: String,
    window: &gtk4::Window,
    url: &str,
    private: bool,
    start: Start,
) -> webkit6::WebView {
    let (view, blocker, own_session) = match &start {
        Start::Address {
            block_ads,
            own_session,
            ..
        } => {
            let blocker = helper.blocker.page(*block_ads);
            blocker.manager.add_script(&webkit6::UserScript::for_world(
                asks::MENU_SCRIPT,
                webkit6::UserContentInjectedFrames::AllFrames,
                webkit6::UserScriptInjectionTime::Start,
                asks::WORLD,
                &[],
                &[],
            ));
            logins::add_script(&blocker.manager);
            let session = match own_session {
                Some(own) => own.session().clone(),
                None if private => helper.private_session(),
                None => helper.session.clone(),
            };
            let view = webkit6::WebView::builder()
                .user_content_manager(&blocker.manager)
                .web_context(&helper.context)
                .network_session(&session)
                .build();
            (view, blocker, own_session.clone())
        }
        Start::Opener {
            view,
            blocker,
            own_session,
        } => {
            let view = webkit6::WebView::builder()
                .user_content_manager(&blocker.manager)
                .related_view(view)
                .build();
            (view, blocker.clone(), own_session.clone())
        }
    };
    configure_page(&view);
    // The shell's color until the page draws, never a white flash; then
    // white where the page draws nothing, as it was written for.
    let drawn = Rc::new(std::cell::Cell::new(false));
    if let Some(color) = background_color(&helper.settings.borrow()) {
        view.set_background_color(&color);
    }
    view.connect_load_changed({
        let drawn = drawn.clone();
        move |view, event| {
            if event == webkit6::LoadEvent::Committed && !drawn.get() {
                drawn.set(true);
                view.set_background_color(&gdk::RGBA::WHITE);
            }
        }
    });
    let has_crashed = Rc::new(RefCell::new(false));
    let favicon = Rc::new(RefCell::new(String::new()));
    let favicon_data = Rc::new(RefCell::new(String::new()));
    let meta = Rc::new(RefCell::new(PageMeta::default()));
    let login = LoginState::default();

    let weak = Rc::downgrade(helper);
    let report = {
        let tile = tile.clone();
        move || {
            if let Some(helper) = weak.upgrade() {
                helper.report(&tile);
            }
        }
    };
    view.connect_title_notify({
        let report = report.clone();
        let window = window.downgrade();
        move |view| {
            // The tab shows the window's title, as for any window.
            if let (Some(window), Some(title)) = (window.upgrade(), view.title()) {
                if !title.is_empty() {
                    window.set_title(Some(&title));
                }
            }
            report();
        }
    });
    for property in [
        "uri",
        "estimated-load-progress",
        "is-playing-audio",
        "is-loading",
    ] {
        view.connect_notify_local(Some(property), {
            let report = report.clone();
            move |_, _| report()
        });
    }
    if let Some(history) = view.back_forward_list() {
        // Not bound by webkit6 (a raw pointer argument): connected by name.
        history.connect_local("changed", false, {
            let report = report.clone();
            move |_| {
                report();
                None
            }
        });
    }
    // Nothing of a private page is written down: what it says of itself is not
    // read, and its icon is told without a file.
    if private {
        view.connect_favicon_notify({
            let report = report.clone();
            let favicon_data = favicon_data.clone();
            move |view| {
                *favicon_data.borrow_mut() = view
                    .favicon()
                    .map(|texture| glib::base64_encode(&texture.save_to_png_bytes()).into())
                    .unwrap_or_default();
                report();
            }
        });
    } else {
        connect_page_meta(&view, &meta, &helper.icons, &report);
        view.connect_favicon_notify({
            let report = report.clone();
            let favicon = favicon.clone();
            move |view| {
                *favicon.borrow_mut() = view
                    .favicon()
                    .and_then(|texture| {
                        page_icon::save(texture.save_to_png_bytes().as_ref(), "png")
                    })
                    .unwrap_or_default();
                report();
            }
        });
    }
    let weak = Rc::downgrade(helper);
    let field = {
        let tile = tile.clone();
        move |field| {
            if let Some(helper) = weak.upgrade() {
                helper.send(&Event::LoginField {
                    tile: tile.clone(),
                    field,
                });
            }
        }
    };
    let weak = Rc::downgrade(helper);
    let key = {
        let tile = tile.clone();
        move |key| {
            if let Some(helper) = weak.upgrade() {
                helper.send(&Event::LoginKey {
                    tile: tile.clone(),
                    key,
                });
            }
        }
    };
    logins::connect(&blocker.manager, &tile, &view, &login, &report, field, key);
    view.connect_web_process_terminated({
        let report = report.clone();
        let has_crashed = has_crashed.clone();
        move |_, reason| {
            if reason != webkit6::WebProcessTerminationReason::TerminatedByApi {
                *has_crashed.borrow_mut() = true;
                report();
            }
        }
    });

    // What a page opened by another downloads before it shows anything is its
    // opener's: its own tile goes at once when it only downloads.
    let downloads_to = match &start {
        Start::Address { .. } => None,
        Start::Opener { view, .. } => downloads::tile_of(view),
    };
    downloads::set_tile(&view, downloads_to.as_deref().unwrap_or(&tile));
    // A page that only downloads, opened by another, closes: nothing ever
    // shows in it.
    let on_alone = matches!(start, Start::Opener { .. }).then(|| {
        let weak = Rc::downgrade(helper);
        let tile = tile.clone();
        move || {
            if let Some(helper) = weak.upgrade() {
                helper.close_itself(&tile);
            }
        }
    });
    downloads::connect(&view, on_alone);
    asks::connect(helper, &tile, &view);
    connect_notifications(helper, &tile, &view);
    view.connect_query_permission_state({
        let weak = Rc::downgrade(helper);
        move |_, query| {
            let (Some(helper), Some(origin), Some(name)) =
                (weak.upgrade(), query.security_origin(), query.name())
            else {
                return false;
            };
            query.finish(if private {
                webkit6::PermissionState::Prompt
            } else {
                permission_state(&helper.settings.borrow(), &origin.to_str(), &name)
            });
            true
        }
    });
    view.connect_load_changed({
        let weak = Rc::downgrade(helper);
        let tile = tile.clone();
        move |view, event| {
            let Some(helper) = weak.upgrade() else {
                return;
            };
            match event {
                // What the page before asked is moot.
                webkit6::LoadEvent::Started => helper.asks.withdraw(&helper, &tile),
                webkit6::LoadEvent::Finished => helper.save_session(&tile),
                webkit6::LoadEvent::Committed => {
                    downloads::set_tile(view, &tile);
                    if let Some(own) = helper
                        .pages
                        .borrow()
                        .get(&tile)
                        .and_then(|page| page.own_session.as_ref())
                    {
                        let uri = view.uri().and_then(|uri| url::Url::parse(&uri).ok());
                        let host = uri.as_ref().and_then(|uri| uri.host_str());
                        own.set_host(&tile, host.unwrap_or_default());
                    }
                }
                _ => {}
            }
        }
    });
    connect_new_pages(helper, &tile, &view);

    let replaces = window.is_visible();
    window.set_child(Some(&view));
    if replaces {
        // In place of the page that had the keyboard.
        view.grab_focus();
    }
    helper.pages.borrow_mut().insert(
        tile.clone(),
        Page {
            window: window.clone(),
            view: view.clone(),
            url: url.to_owned(),
            private,
            blocker,
            own_session,
            has_crashed,
            drawn,
            favicon,
            favicon_data,
            meta,
            login,
        },
    );
    // Its opener loads it.
    let Start::Address { history, .. } = start else {
        return view;
    };
    // Once it is filtered, and signed in where the others are.
    let url = url.to_owned();
    let load = {
        let view = view.clone();
        move || {
            never_send_again(&view, &url, if replaces { 2 } else { 1 });
            if replaces {
                load_anew(&view);
            }
            load_with_session(&view, &url, history);
        }
    };
    let weak = Rc::downgrade(helper);
    let when_filtered = move || {
        if let Some(helper) = weak.upgrade() {
            helper.blocker.when_ready(load);
        }
    };
    let pages = helper.pages.borrow();
    match pages.get(&tile).and_then(|page| page.own_session.as_ref()) {
        Some(own) => own.start(when_filtered),
        None => {
            drop(pages);
            when_filtered();
        }
    }
    view
}

/// Keeps the page [view] opens again on, [url], from sending the form it came
/// from once more (an order, a payment), or a frame's: its address is loaded
/// instead. Until its first [loads] are done: the user's own come after. The
/// form's page is then still next to it in the history, which passes over it.
fn never_send_again(view: &webkit6::WebView, url: &str, loads: u32) {
    let committed = Rc::new(std::cell::Cell::new(0));
    let is_over = Rc::new(std::cell::Cell::new(false));
    let shown = Rc::new(RefCell::new(None));
    view.connect_load_changed({
        let (is_over, shown) = (is_over.clone(), shown.clone());
        move |view, event| match event {
            webkit6::LoadEvent::Committed => {
                committed.set(committed.get() + 1);
                *shown.borrow_mut() = view
                    .back_forward_list()
                    .and_then(|history| history.current_item());
            }
            webkit6::LoadEvent::Finished if committed.get() >= loads => is_over.set(true),
            _ => {}
        }
    });
    let url = url.to_owned();
    view.connect_decide_policy(move |view, decision, kind| {
        if kind != webkit6::PolicyDecisionType::NavigationAction {
            return false;
        }
        let Some(mut action) = decision
            .downcast_ref::<webkit6::NavigationPolicyDecision>()
            .and_then(|decision| decision.navigation_action())
        else {
            return false;
        };
        let sends_again = matches!(
            action.navigation_type(),
            webkit6::NavigationType::BackForward
                | webkit6::NavigationType::Reload
                | webkit6::NavigationType::FormResubmitted
        ) && action
            .request()
            .and_then(|request| request.http_method())
            .is_some_and(|method| method != "GET");
        if !sends_again {
            return false;
        }
        if is_over.get() {
            let Some(next) = past_the_same_page(view, &mut action, shown.borrow().as_ref()) else {
                return false;
            };
            decision.ignore();
            if let Some(next) = next {
                let view = view.clone();
                glib::idle_add_local_once(move || view.go_to_back_forward_list_item(&next));
            }
            return true;
        }
        is_over.set(true);
        decision.ignore();
        let (view, url) = (view.clone(), url.clone());
        glib::idle_add_local_once(move || view.load_uri(&url));
        true
    });
}

/// Where [action], back or forward from [shown] to a page at its address, goes
/// past it, if there is any further; none for any other.
fn past_the_same_page(
    view: &webkit6::WebView,
    action: &mut webkit6::NavigationAction,
    shown: Option<&webkit6::BackForwardListItem>,
) -> Option<Option<webkit6::BackForwardListItem>> {
    if action.navigation_type() != webkit6::NavigationType::BackForward
        || shown?.uri()? != action.request()?.uri()?
    {
        return None;
    }
    // The page gone to is already the current one.
    let history = view.back_forward_list()?;
    let step = [-1, 1]
        .into_iter()
        .find(|step| history.nth_item(-step).as_ref() == shown)?;
    Some(history.nth_item(step))
}

/// Has [view] load its first page twice: from the history it is given, the
/// frames of a page open on the address they ended on, past those that gave
/// them their cookies; loaded again, on their own.
fn load_anew(view: &webkit6::WebView) {
    let handler = Rc::new(RefCell::new(None));
    let id = view.connect_load_changed({
        let handler = handler.clone();
        move |view, event| {
            if event == webkit6::LoadEvent::Committed {
                if let Some(handler) = handler.borrow_mut().take() {
                    view.disconnect(handler);
                    let view = view.clone();
                    glib::idle_add_local_once(move || view.reload());
                }
            }
        }
    });
    *handler.borrow_mut() = Some(id);
}

/// WebKit's settings for every page.
fn configure_page(view: &webkit6::WebView) {
    if let Some(settings) = WebViewExt::settings(view) {
        settings.set_enable_smooth_scrolling(true);
        settings.set_enable_page_cache(memory::keeps_left_pages());
    }
}

/// Loads [url] in [view] with the back and forward history it had
/// ([session]), where it left it when it was on [url].
fn load_with_session(view: &webkit6::WebView, url: &str, session: Option<Vec<u8>>) {
    if let Some(session) = session {
        view.restore_session_state(&webkit6::WebViewSessionState::new(
            &glib::Bytes::from_owned(session),
        ));
        let current = view
            .back_forward_list()
            .and_then(|list| list.current_item());
        if let Some(current) = current {
            if current.uri().as_deref() == Some(url) {
                view.go_to_back_forward_list_item(&current);
                return;
            }
        }
    }
    view.load_uri(url);
}

/// Gives the shell the notifications of the page in [view].
fn connect_notifications(helper: &Rc<Helper>, tile: &str, view: &webkit6::WebView) {
    let weak = Rc::downgrade(helper);
    let tile = tile.to_owned();
    view.connect_show_notification(move |view, notification| {
        let Some(helper) = weak.upgrade() else {
            return false;
        };
        let id = notification.id();
        let text = |value: Option<glib::GString>| value.map(String::from).unwrap_or_default();
        notification.connect_closed({
            let weak = weak.clone();
            let tile = tile.clone();
            move |_| {
                if let Some(helper) = weak.upgrade() {
                    if helper.notifications.borrow_mut().remove(&id).is_some() {
                        helper.send(&Event::NotificationClosed {
                            tile: tile.clone(),
                            id,
                        });
                    }
                }
            }
        });
        helper.send(&Event::Notified {
            tile: tile.clone(),
            id,
            origin: asks::origin(view),
            title: text(notification.title()),
            body: text(notification.body()),
        });
        helper
            .notifications
            .borrow_mut()
            .insert(id, (tile.clone(), notification.clone()));
        true
    });
}

/// Keeps [meta] to what the page in [view] says of itself: forgotten as a
/// load starts, read once it has finished, and again each time the page
/// changes its icon.
fn connect_page_meta(
    view: &webkit6::WebView,
    meta: &Rc<RefCell<PageMeta>>,
    icons: &Rc<PageIcons>,
    report: &(impl Fn() + Clone + 'static),
) {
    let reader = MetaReader {
        meta: meta.clone(),
        icons: icons.clone(),
        reads: Rc::default(),
        report: report.clone(),
    };
    let loads = Rc::new(Cell::new(0_u64));
    view.connect_load_changed(move |view, event| match event {
        webkit6::LoadEvent::Started => {
            reader.reads.set(reader.reads.get() + 1);
            *reader.meta.borrow_mut() = PageMeta::default();
            (reader.report)();
        }
        webkit6::LoadEvent::Committed => {
            loads.set(loads.get() + 1);
            let load = loads.get();
            let loads = loads.clone();
            let reader = reader.clone();
            let view = view.downgrade();
            glib::MainContext::default().spawn_local(async move {
                loop {
                    let Some(change) = view.upgrade().map(|view| {
                        view.call_async_javascript_function_future(
                            ICON_CHANGE_SCRIPT,
                            None,
                            Some(asks::WORLD),
                            None,
                        )
                    }) else {
                        return;
                    };
                    // Fails once the page is left.
                    if change.await.is_err() || loads.get() != load {
                        return;
                    }
                    if let Some(view) = view.upgrade() {
                        reader.read(&view);
                    }
                }
            });
        }
        webkit6::LoadEvent::Finished => reader.read(view),
        _ => {}
    });
}

/// Reads a page's [`PageMeta`] and fetches the icons it names.
#[derive(Clone)]
struct MetaReader<R> {
    meta: Rc<RefCell<PageMeta>>,
    icons: Rc<PageIcons>,
    /// Counts the loads and the reads: what an older one gives is dropped.
    reads: Rc<Cell<u64>>,
    report: R,
}

impl<R: Fn() + Clone + 'static> MetaReader<R> {
    /// Reads what the page in [view] says of itself, then fetches its large
    /// icon, and its favicon when it changed it.
    fn read(&self, view: &webkit6::WebView) {
        let reader = self.clone();
        let read = self.reads.get() + 1;
        self.reads.set(read);
        view.evaluate_javascript(
            PAGE_META_SCRIPT,
            Some(asks::WORLD),
            None,
            None::<&gtk4::gio::Cancellable>,
            move |result| {
                let Some(mut said) = result
                    .ok()
                    .and_then(|value| serde_json::from_str::<PageMeta>(&value.to_str()).ok())
                    .filter(|_| reader.reads.get() == read)
                else {
                    return;
                };
                let (links, manifest) = (said.icons.clone(), said.manifest.clone());
                let icon_changed = said.icon_changed;
                said.changed_favicon = reader.meta.borrow().changed_favicon.clone();
                *reader.meta.borrow_mut() = said;
                (reader.report)();
                glib::MainContext::default().spawn_local(async move {
                    if icon_changed {
                        let favicon = reader.icons.favicon(&links).await;
                        if reader.reads.get() != read {
                            return;
                        }
                        reader.meta.borrow_mut().changed_favicon = favicon.unwrap_or_default();
                        (reader.report)();
                    }
                    // Then its large icon, which may take a download or two.
                    let icon = reader.icons.icon(links, &manifest).await;
                    if let Some(icon) = icon.filter(|_| reader.reads.get() == read) {
                        reader.meta.borrow_mut().icon = icon;
                        (reader.report)();
                    }
                });
            },
        );
    }
}

/// Where the pages a page asks for go.
///
/// - In a new tile next to its own, which the shell makes: a link followed
///   with the middle button or `Ctrl`, and the context menu's *Open link in
///   new tab* (in place of WebKit's link in a new window).
/// - In a tile of its own over this one, which the shell makes too: a
///   `target=_blank` link and `window.open` ([`open_related`]).
fn connect_new_pages(helper: &Rc<Helper>, tile: &str, view: &webkit6::WebView) {
    let request_tile = {
        let weak = Rc::downgrade(helper);
        let tile = tile.to_owned();
        move |url: String| {
            if let Some(helper) = weak.upgrade() {
                if !url.is_empty() {
                    helper.send(&Event::NewTileRequested {
                        tile: tile.clone(),
                        url,
                    });
                }
            }
        }
    };

    view.connect_decide_policy({
        move |_, decision, kind| {
            if !matches!(
                kind,
                webkit6::PolicyDecisionType::NavigationAction
                    | webkit6::PolicyDecisionType::NewWindowAction
            ) {
                return false;
            }
            let Some(mut action) = decision
                .downcast_ref::<webkit6::NavigationPolicyDecision>()
                .and_then(|decision| decision.navigation_action())
            else {
                return false;
            };
            let control = action.modifiers() & gdk::ModifierType::CONTROL_MASK.bits() != 0;
            let middle = action.mouse_button() == 2;
            if action.navigation_type() != webkit6::NavigationType::LinkClicked
                || !(middle || control)
            {
                return false;
            }
            let url = action
                .request()
                .and_then(|request| request.uri())
                .map(String::from)
                .unwrap_or_default();
            decision.ignore();
            request_tile(url);
            true
        }
    });

    // `create` wants the new page's web view; the binding cannot answer none
    // (a page refused), so it is connected by name.
    view.connect_local("create", false, {
        let weak = Rc::downgrade(helper);
        let tile = tile.to_owned();
        move |values| {
            let helper = weak.upgrade()?;
            let opener = values.first()?.get::<webkit6::WebView>().ok()?;
            let url = values
                .get(1)
                .and_then(|action| action.get::<webkit6::NavigationAction>().ok())
                .and_then(|mut action| action.request())
                .and_then(|request| request.uri())
                .map(String::from)
                .filter(|url| !url.is_empty())
                .unwrap_or_else(|| "about:blank".to_owned());
            let opened = open_related(&helper, &tile, &opener, url)?;
            Some(opened.upcast::<gtk4::Widget>().to_value())
        }
    });
}

/// The page [tile]'s, in [opener], opens on [url]: one like any other, under a
/// tile of its own. The shell is told once WebKit says it is ready to show, and
/// asks for its window as for any page ([`open`]).
fn open_related(
    helper: &Rc<Helper>,
    tile: &str,
    opener: &webkit6::WebView,
    url: String,
) -> Option<webkit6::WebView> {
    let (private, start) = {
        let pages = helper.pages.borrow();
        let page = pages.get(tile)?;
        let start = Start::Opener {
            view: opener.clone(),
            blocker: page.blocker.clone(),
            own_session: page.own_session.clone(),
        };
        (page.private, start)
    };
    let opened = uuid::Uuid::new_v4().hyphenated().to_string();
    let window = page_window(helper, &opened, &url);
    let view = show_page(helper, opened.clone(), &window, &url, private, start);
    view.connect_ready_to_show({
        let weak = Rc::downgrade(helper);
        let (tile, opened) = (tile.to_owned(), opened.clone());
        move |_| {
            if let Some(helper) = weak.upgrade() {
                helper.opened.borrow_mut().insert(opened.clone());
                helper.send(&Event::PageOpened {
                    tile: tile.clone(),
                    opened: opened.clone(),
                    url: url.clone(),
                });
            }
        }
    });
    view.connect_close({
        let weak = Rc::downgrade(helper);
        move |_| {
            if let Some(helper) = weak.upgrade() {
                helper.close_itself(&opened);
            }
        }
    });
    Some(view)
}

/// The page's own keys and buttons: the address entry (drawn by the shell),
/// history and reload.
fn add_shortcuts(helper: &Rc<Helper>, tile: &str, window: &gtk4::Window) {
    let keys = gtk4::EventControllerKey::new();
    keys.set_propagation_phase(gtk4::PropagationPhase::Capture);
    keys.connect_key_pressed({
        let weak = Rc::downgrade(helper);
        let tile = tile.to_owned();
        move |_, key, _, modifiers| {
            let Some(helper) = weak.upgrade() else {
                return glib::Propagation::Proceed;
            };
            let Some(view) = helper.view(&tile) else {
                return glib::Propagation::Proceed;
            };
            let modifiers = modifiers
                & (gdk::ModifierType::SHIFT_MASK
                    | gdk::ModifierType::CONTROL_MASK
                    | gdk::ModifierType::ALT_MASK
                    | gdk::ModifierType::SUPER_MASK
                    | gdk::ModifierType::META_MASK);
            let control = modifiers == gdk::ModifierType::CONTROL_MASK;
            let alt = modifiers == gdk::ModifierType::ALT_MASK;
            let none = modifiers.is_empty();
            match key {
                gdk::Key::l | gdk::Key::L if control => {
                    helper.send(&Event::AddressRequested { tile: tile.clone() })
                }
                gdk::Key::F6 if none => {
                    helper.send(&Event::AddressRequested { tile: tile.clone() })
                }
                gdk::Key::Left if alt => view.go_back(),
                gdk::Key::Right if alt => view.go_forward(),
                gdk::Key::F5 if none => view.reload(),
                gdk::Key::r | gdk::Key::R if control => view.reload(),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        }
    });
    window.add_controller(keys);

    // Saving is the page's own first (an editor): WebKit lets through what
    // the page does not take.
    let save = gtk4::EventControllerKey::new();
    save.set_propagation_phase(gtk4::PropagationPhase::Bubble);
    save.connect_key_pressed({
        let weak = Rc::downgrade(helper);
        let tile = tile.to_owned();
        move |_, key, _, modifiers| {
            let modifiers = modifiers
                & (gdk::ModifierType::SHIFT_MASK
                    | gdk::ModifierType::CONTROL_MASK
                    | gdk::ModifierType::ALT_MASK
                    | gdk::ModifierType::SUPER_MASK
                    | gdk::ModifierType::META_MASK);
            if modifiers != gdk::ModifierType::CONTROL_MASK
                || !matches!(key, gdk::Key::s | gdk::Key::S)
            {
                return glib::Propagation::Proceed;
            }
            if let Some(helper) = weak.upgrade() {
                if let Some(view) = helper.view(&tile) {
                    downloads::save_page(&helper, &tile, &view);
                }
            }
            glib::Propagation::Stop
        }
    });
    window.add_controller(save);

    // The mouse's back and forward buttons (`BTN_SIDE`, `BTN_EXTRA`; the
    // compositor sends `BTN_BACK` and `BTN_FORWARD` as them).
    let buttons = gtk4::GestureClick::new();
    buttons.set_button(0);
    buttons.set_propagation_phase(gtk4::PropagationPhase::Capture);
    buttons.connect_pressed({
        let weak = Rc::downgrade(helper);
        let tile = tile.to_owned();
        move |gesture, _, _, _| {
            let Some(view) = weak.upgrade().and_then(|helper| helper.view(&tile)) else {
                return;
            };
            match gesture.current_button() {
                8 => view.go_back(),
                9 => view.go_forward(),
                _ => return,
            }
            gesture.set_state(gtk4::EventSequenceState::Claimed);
        }
    });
    window.add_controller(buttons);
}
