//! The messages between the compositor and the Browser's helper: one JSON
//! object per line, over the socket the compositor hands the helper. Pages
//! are named by the uuid of the tile that shows them.

use serde::{Deserialize, Serialize};

/// The environment variable naming the helper's end of the socket.
pub const SOCKET_FD_ENV: &str = "VESHELL_BROWSER_SOCKET";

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
    /// The shell's theme is dark: the pages are told so
    /// (`prefers-color-scheme`), and those with a dark look of their own
    /// show it.
    pub dark: bool,
    /// The shell's surface color (`#rrggbb`), which a page's window shows
    /// until the page starts to draw; empty for GTK's own.
    pub background: String,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            cookies: CookiePolicy::default(),
            block_ads: true,
            dark: false,
            background: String::new(),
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
}

#[cfg(test)]
mod tests {
    use super::*;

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
    fn a_page_is_not_private_and_blocks_ads_unless_asked() {
        let request: Request =
            serde_json::from_str(r#"{"type":"open","tile":"t","url":"https://a.org"}"#).unwrap();
        assert_eq!(
            request,
            Request::Open {
                tile: "t".into(),
                url: "https://a.org".into(),
                private: false,
                block_ads: true,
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
                dark: true,
                background: "#101418".into(),
            },
        };
        let line = serde_json::to_string(&request).unwrap();
        assert_eq!(
            line,
            r##"{"type":"configure","settings":{"cookies":"noThirdParty","blockAds":true,"dark":true,"background":"#101418"}}"##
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
