//! The messages between the compositor and the Browser's helper: one JSON
//! object per line, over the socket the compositor hands the helper. Pages
//! are named by the uuid of the tile that shows them.

use std::collections::BTreeMap;

use std::io::{ErrorKind, Read};

use serde::{de::DeserializeOwned, Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::vault::contract::Secret;

/// The environment variable naming the helper's end of the socket.
pub const SOCKET_FD_ENV: &str = "VESHELL_BROWSER_SOCKET";

/// [message] as one line of the socket, wiped once sent: it may hold a login.
pub fn encode_line<T: Serialize>(message: &T) -> serde_json::Result<Zeroizing<Vec<u8>>> {
    let mut line = Zeroizing::new(serde_json::to_vec(message)?);
    line.push(b'\n');
    Ok(line)
}

/// How a non-blocking socket was left by [LineReader::read].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reading {
    /// Everything there was is read; more may come.
    Open,
    /// The other end closed the socket.
    Ended,
    /// Reading failed.
    Failed,
}

/// The messages arriving on a non-blocking socket, one JSON object per line.
/// What it reads is wiped once parsed: a message may hold a login.
#[derive(Debug, Default)]
pub struct LineReader {
    pending: Zeroizing<Vec<u8>>,
}

impl LineReader {
    /// Reads all [stream] has for now.
    pub fn read(&mut self, stream: &mut impl Read) -> Reading {
        let mut buffer = Zeroizing::new([0u8; 8192]);
        loop {
            match stream.read(buffer.as_mut()) {
                Ok(0) => return Reading::Ended,
                Ok(read) => self.pending.extend_from_slice(&buffer[..read]),
                Err(error) if error.kind() == ErrorKind::WouldBlock => return Reading::Open,
                Err(error) if error.kind() == ErrorKind::Interrupted => {}
                Err(_) => return Reading::Failed,
            }
        }
    }

    /// The next complete message read, if any.
    pub fn next_message<T: DeserializeOwned>(&mut self) -> Option<serde_json::Result<T>> {
        let end = self.pending.iter().position(|byte| *byte == b'\n')?;
        let line: Zeroizing<Vec<u8>> = Zeroizing::new(self.pending.drain(..=end).collect());
        Some(serde_json::from_slice(&line))
    }
}

/// What the compositor asks the helper.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Request {
    /// Opens a window on [url]. The helper creates the pages' windows in the
    /// order it is asked, and no other toplevel: the compositor gives each new
    /// toplevel of the helper to the oldest page waiting for one.
    Open {
        tile: String,
        url: String,
        /// A private page: its cookies, cache and storage live in memory and
        /// go with the last private page; nothing of it is saved.
        #[serde(default)]
        private: bool,
        /// Whether the page blocks ads, while `browser.blockAds` is on.
        #[serde(default = "blocks_ads")]
        block_ads: bool,
        /// Whether the page takes third-party cookies, while
        /// `browser.cookies` refuses them.
        #[serde(default)]
        third_party_cookies: bool,
        /// The shell's words for the page's own menus, in its language.
        #[serde(default)]
        labels: Labels,
    },
    Load {
        tile: String,
        url: String,
    },
    Navigate {
        tile: String,
        action: Navigation,
    },
    /// Whether the page blocks ads, while `browser.blockAds` is on: it loads
    /// again to follow.
    BlockAds {
        tile: String,
        block_ads: bool,
    },
    /// Whether the page takes third-party cookies, while `browser.cookies`
    /// refuses them: it is made again, in a session of its own or not.
    ThirdPartyCookies {
        tile: String,
        allowed: bool,
    },
    /// The user's answer to what a page asked ([`Event::Asked`]).
    Answer {
        id: u64,
        answer: Answer,
    },
    /// The user opened a page's notification, or dismissed it.
    Notification {
        id: u64,
        opened: bool,
    },
    /// Cancels a download ([`Event::Download`]).
    CancelDownload {
        id: String,
    },
    /// Fills the login the page shows ([`PageState::login_origin`]), if it is
    /// still on [origin]: answered by [`Event::LoginFilled`].
    FillLogin {
        id: u64,
        tile: String,
        origin: String,
        user_name: Secret,
        /// Nothing when the vault keeps it to itself.
        password: Option<Secret>,
    },
    /// Fills the one-time code field the page shows
    /// ([`PageState::login_is_code`]), if it is still on [origin]: answered by
    /// [`Event::LoginFilled`].
    FillCode {
        id: u64,
        tile: String,
        origin: String,
        code: Secret,
    },
    /// Whether the shell shows its list of accounts below the page's login
    /// field ([`Event::LoginField`]): the page's script then takes the keys
    /// it needs ([`Event::LoginKey`]).
    LoginList {
        tile: String,
        shown: bool,
    },
    /// Removes the tile's back and forward history.
    Forget {
        tile: String,
    },
    /// Closes the page: its window, its web view and its web process.
    Close {
        tile: String,
    },
    /// The shell's Browser settings: sent as the helper starts, before any
    /// page, and as they change.
    Configure {
        settings: Settings,
    },
}

fn blocks_ads() -> bool {
    true
}

/// The shell's Browser settings that the pages follow.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// `browser.cookies`.
    pub cookies: CookiePolicy,
    /// `browser.blockAds`: the content blocker.
    pub block_ads: bool,
    /// `browser.askDownloadLocation`: every download asks where to save it,
    /// not only what the user saves.
    pub ask_download_location: bool,
    /// The shell's theme is dark: the pages are told so
    /// (`prefers-color-scheme`), and those with a dark look of their own
    /// show it.
    pub dark: bool,
    /// The shell's surface color (`#rrggbb`), which a page's window shows
    /// until the page starts to draw; empty for GTK's own.
    pub background: String,
    /// What the user answered, for good, to the sites that asked for a
    /// permission: by origin, then by permission.
    pub permissions: BTreeMap<String, BTreeMap<String, bool>>,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            cookies: CookiePolicy::default(),
            block_ads: true,
            ask_download_location: false,
            dark: false,
            background: String::new(),
            permissions: BTreeMap::new(),
        }
    }
}

/// Which cookies the pages accept (`browser.cookies`).
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CookiePolicy {
    All,
    /// Not those of the other sites a page loads from (trackers, mostly).
    #[default]
    NoThirdParty,
    None,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Navigation {
    Back,
    Forward,
    Reload,
    Stop,
    /// Saves the page in the user's downloads ([`Event::Download`]).
    Save,
}

/// What the helper reports.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    Page {
        tile: String,
        page: PageState,
    },
    /// The page's keyboard asked for the address entry (`Ctrl+L`, `F6`).
    AddressRequested {
        tile: String,
    },
    /// The page's window closed without the compositor asking.
    Closed {
        tile: String,
    },
    /// The page asked for [url] in a tile of its own: a link opened with the
    /// middle button, `Ctrl` or the menu's *Open link in new tab*. (A
    /// `target=_blank` link and `window.open` open in a dialog of the tile.)
    NewTileRequested {
        tile: String,
        url: String,
    },
    /// The page asks the user something, for the shell to draw. Its answer
    /// names [id].
    Asked {
        tile: String,
        id: u64,
        /// The site asking (`https://example.org`).
        origin: String,
        /// Asked by a dialog of the tile rather than by its page.
        popup: bool,
        ask: Ask,
    },
    /// The page no longer asks [id]: it went, or withdrew it.
    AskWithdrawn {
        tile: String,
        id: u64,
    },
    /// The page shows a notification.
    Notified {
        tile: String,
        id: u64,
        /// The site it is from (`https://example.org`).
        origin: String,
        title: String,
        body: String,
    },
    /// A download of the page started, went on, or ended.
    Download {
        tile: String,
        download: DownloadState,
    },
    /// Whether the page was given the login of [`Request::FillLogin`], or
    /// the code of [`Request::FillCode`].
    LoginFilled {
        id: u64,
        filled: bool,
    },
    /// Where the login field the user clicked in is, for the shell's list
    /// below it; nothing once it lost the focus, was typed in, or shows the
    /// page's own suggestions.
    LoginField {
        tile: String,
        field: Option<LoginField>,
    },
    /// A key the user pressed in the login field for the shell's list.
    LoginKey {
        tile: String,
        key: LoginKey,
    },
    /// The page closed its notification [id].
    NotificationClosed {
        tile: String,
        id: u64,
    },
}

/// A login field's place in its page's window, in the window's logical
/// pixels: the shell places its list below it from the window's corner.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct LoginField {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

/// The keys of the shell's list below a login field.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LoginKey {
    Down,
    Up,
    Enter,
    Escape,
}

/// A file a page downloads.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DownloadState {
    /// Its own, whichever helper reports it.
    pub id: String,
    /// Where it is saved: an empty file until it finished.
    pub path: String,
    /// The bytes received so far.
    pub received: u64,
    /// Those to receive; 0 while the server does not say.
    pub total: u64,
    pub status: DownloadStatus,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DownloadStatus {
    Running,
    Finished,
    /// Also when the helper stopped under it.
    Failed,
    /// By the user.
    Cancelled,
}

/// What a page asks the user.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum Ask {
    /// `alert`.
    Alert { message: String },
    /// `confirm`.
    Confirm { message: String },
    /// `prompt`, with the text it proposes.
    Prompt { message: String, text: String },
    /// Leaving a page that says it has changes to lose.
    Leave,
    /// `notifications`, `geolocation`, `camera`, `microphone`,
    /// `cameraAndMicrophone` or `clipboard`.
    Permission { permission: String },
    /// A user name and a password, for a server or a proxy.
    Auth {
        host: String,
        realm: String,
        proxy: bool,
        /// Those given before were refused.
        retry: bool,
        user: String,
    },
    /// Files to send.
    Files {
        multiple: bool,
        filter: Option<FileFilter>,
    },
    /// Where to save a file, under this name in this folder at first: the
    /// answer's only file.
    Save { name: String, folder: String },
    /// An option of a list (`<select>`), drawn at this place of the page.
    Select {
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        options: Vec<SelectOption>,
    },
    /// An entry of the context menu, opened at this point of the page.
    Menu {
        x: i32,
        y: i32,
        entries: Vec<MenuEntry>,
    },
}

/// The files an input takes.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FileFilter {
    pub name: String,
    pub patterns: Vec<FilePattern>,
}

/// A glob (0) or a MIME type (1), as the file chooser's portal numbers them.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FilePattern {
    pub kind: u32,
    pub pattern: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SelectOption {
    pub label: String,
    pub enabled: bool,
    /// The name of the options that follow (`<optgroup>`).
    pub group: bool,
    /// Under such a name.
    pub child: bool,
    pub selected: bool,
}

/// An entry of the context menu, named by what it does; a separator does
/// nothing.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MenuEntry {
    pub action: String,
    pub enabled: bool,
}

impl MenuEntry {
    pub fn separator() -> Self {
        Self {
            action: String::new(),
            enabled: false,
        }
    }

    pub fn is_separator(&self) -> bool {
        self.action.is_empty()
    }
}

/// The user's answer to an [`Ask`]; refused by default.
#[derive(Debug, Default, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Answer {
    pub accepted: bool,
    /// What was typed, the user name, or the context menu's entry.
    pub text: String,
    pub password: String,
    /// The option chosen in a list.
    pub index: Option<u32>,
    /// The paths of the files to send, or the one to save to.
    pub files: Vec<String>,
}

/// The shell's words in the page's menus, which WebKit says in its own
/// otherwise; an empty one keeps WebKit's.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Labels {
    pub open_link_in_new_tab: String,
}

/// What the shell shows of a page.
#[derive(Debug, Default, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PageState {
    pub uri: String,
    pub title: String,
    pub progress: f64,
    pub is_loading: bool,
    pub can_go_back: bool,
    pub can_go_forward: bool,
    /// The page's icon: a PNG file in the user's cache, named after its
    /// content (so a changed icon is a new path); empty while it has none.
    pub favicon: String,
    /// What the page says of itself once loaded (its Open Graph and meta
    /// tags), for its tile's placeholder: the site's name, a description
    /// and the first paragraph of its content. Empty for a private page, and while loading.
    pub site_name: String,
    pub description: String,
    pub excerpt: String,
    /// The page's large icon (an SVG, else a PNG of at least 96 pixels, in
    /// the user's cache), for its tile's placeholder; empty while unknown, when
    /// the page has none, and for a private page.
    pub icon: String,
    /// The page's web process (or the whole helper) crashed or was killed.
    pub has_crashed: bool,
    /// The page plays sound.
    pub is_playing_audio: bool,
    /// What the names of the pages' media players start with on the session
    /// bus, after `org.mpris.MediaPlayer2.`.
    pub player: String,
    /// The site (`https://example.org`) whose page shows a login to fill;
    /// empty otherwise.
    pub login_origin: String,
    /// The login asks a one-time code, not a user name and a password.
    pub login_is_code: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_login_key_is_a_tagged_line() {
        let event = Event::LoginKey {
            tile: "t".into(),
            key: LoginKey::Down,
        };
        assert_eq!(
            serde_json::to_string(&event).unwrap(),
            r#"{"type":"login_key","tile":"t","key":"down"}"#
        );
    }

    #[test]
    fn requests_are_tagged_lines() {
        let request = Request::Navigate {
            tile: "t".into(),
            action: Navigation::Back,
        };
        let line = serde_json::to_string(&request).unwrap();
        assert_eq!(line, r#"{"type":"navigate","tile":"t","action":"back"}"#);
        assert_eq!(serde_json::from_str::<Request>(&line).unwrap(), request);
    }

    #[test]
    fn a_page_is_not_private_and_has_no_exception_unless_asked() {
        let request: Request =
            serde_json::from_str(r#"{"type":"open","tile":"t","url":"https://a.org"}"#).unwrap();
        assert_eq!(
            request,
            Request::Open {
                tile: "t".into(),
                url: "https://a.org".into(),
                private: false,
                block_ads: true,
                third_party_cookies: false,
                labels: Labels::default(),
            }
        );
    }

    #[test]
    fn labels_are_camel_case() {
        let request: Request = serde_json::from_str(
            r#"{"type":"open","tile":"t","url":"u","labels":{"openLinkInNewTab":"Nouvel onglet"}}"#,
        )
        .unwrap();
        let Request::Open { labels, .. } = request else {
            panic!("not an open: {request:?}");
        };
        assert_eq!(labels.open_link_in_new_tab, "Nouvel onglet");
    }

    #[test]
    fn settings_are_a_tagged_line_in_camel_case() {
        let request = Request::Configure {
            settings: Settings {
                cookies: CookiePolicy::NoThirdParty,
                block_ads: true,
                ask_download_location: false,
                dark: true,
                background: "#101418".into(),
                permissions: [(
                    "https://a.org".to_owned(),
                    [("notifications".to_owned(), true)].into(),
                )]
                .into(),
            },
        };
        let line = serde_json::to_string(&request).unwrap();
        assert_eq!(
            line,
            r##"{"type":"configure","settings":{"cookies":"noThirdParty","blockAds":true,"askDownloadLocation":false,"dark":true,"background":"#101418","permissions":{"https://a.org":{"notifications":true}}}}"##
        );
        assert_eq!(serde_json::from_str::<Request>(&line).unwrap(), request);
    }

    #[test]
    fn third_party_cookies_are_refused_unless_said_otherwise() {
        let settings: Settings = serde_json::from_str("{}").unwrap();
        assert_eq!(settings.cookies, CookiePolicy::NoThirdParty);
        assert!(settings.block_ads);
    }

    #[test]
    fn debug_never_shows_a_login() {
        let request = Request::FillLogin {
            id: 1,
            tile: "t".into(),
            origin: "https://a.org".into(),
            user_name: Secret::new("alice"),
            password: Some(Secret::new("hunter2")),
        };
        let shown = format!("{request:?}");
        assert!(!shown.contains("hunter2") && !shown.contains("alice"));
        let line = serde_json::to_string(&request).unwrap();
        assert_eq!(serde_json::from_str::<Request>(&line).unwrap(), request);
        let request = Request::FillCode {
            id: 2,
            tile: "t".into(),
            origin: "https://a.org".into(),
            code: Secret::new("287082"),
        };
        assert!(!format!("{request:?}").contains("287082"));
        let line = serde_json::to_string(&request).unwrap();
        assert_eq!(serde_json::from_str::<Request>(&line).unwrap(), request);
    }

    #[test]
    fn a_new_tile_request_is_a_tagged_line() {
        let event = Event::NewTileRequested {
            tile: "t".into(),
            url: "https://a.org".into(),
        };
        let line = serde_json::to_string(&event).unwrap();
        assert_eq!(
            line,
            r#"{"type":"new_tile_requested","tile":"t","url":"https://a.org"}"#
        );
    }

    #[test]
    fn a_download_is_a_tagged_line() {
        let event = Event::Download {
            tile: "t".into(),
            download: DownloadState {
                id: "d".into(),
                path: "/a.pdf".into(),
                received: 1,
                total: 2,
                status: DownloadStatus::Running,
            },
        };
        let line = serde_json::to_string(&event).unwrap();
        assert_eq!(
            line,
            r#"{"type":"download","tile":"t","download":{"id":"d","path":"/a.pdf","received":1,"total":2,"status":"running"}}"#
        );
        assert_eq!(serde_json::from_str::<Event>(&line).unwrap(), event);
    }

    #[test]
    fn an_ask_names_its_kind() {
        let event = Event::Asked {
            tile: "t".into(),
            id: 3,
            origin: "https://a.org".into(),
            popup: false,
            ask: Ask::Confirm {
                message: "Sure?".into(),
            },
        };
        let line = serde_json::to_string(&event).unwrap();
        assert_eq!(
            line,
            r#"{"type":"asked","tile":"t","id":3,"origin":"https://a.org","popup":false,"ask":{"kind":"confirm","message":"Sure?"}}"#
        );
        assert_eq!(serde_json::from_str::<Event>(&line).unwrap(), event);
    }

    #[test]
    fn an_answer_refuses_by_default() {
        let answer: Answer = serde_json::from_str("{}").unwrap();
        assert_eq!(answer, Answer::default());
        assert!(!answer.accepted);
    }

    #[test]
    fn page_state_is_camel_case() {
        let event = Event::Page {
            tile: "t".into(),
            page: PageState {
                is_loading: true,
                ..Default::default()
            },
        };
        let line = serde_json::to_string(&event).unwrap();
        assert!(line.contains(r#""isLoading":true"#), "{line}");
        assert_eq!(serde_json::from_str::<Event>(&line).unwrap(), event);
    }
}
