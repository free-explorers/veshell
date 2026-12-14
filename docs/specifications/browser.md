# Browser

## Description

The Browser is a [native application](native_application.md) whose pages are
tiles: a browser "tab" is a tile. App id `veshell.browser`, tracked in issue
#385. The user sees it as *Web* (its name in the launcher, the settings and
its tiles).

Each page is a WebKitGTK web view filling an undecorated GTK window of a
helper process, `veshell browser`. That window is a Wayland client of the
compositor like any other, except that it is the window of a Browser tile:
the shell puts it there without matching it, and draws everything around the
page. GTK only carries the window, its input and its popups; it shows no UI
of its own.

## State

`BrowserNativeState(url, title, favicon, private, …)`: the page's address,
its title once known, and its icon. The tab and the placeholder name the
tile by its title, or by its address without `https://` while it has none
(`browserDisplayUrl`); a new page, and a private one, by the application's
name (`BrowserApplication.title`). A tile with no address is a new page:
the application's own screen, open like any other.

## Favicon

The page's icon is its tile's logo, in the tab and the placeholder
(`WindowIcon`), and it is saved with the tile, so a restored tile shows it
before its page opens. The helper saves each icon as a PNG under the user's
cache (`veshell/favicons/`), named after its content: a changed icon is a new
file, never a stale cached image. WebKit forgets the icon on each load until
the new page's comes; the tile keeps the previous one meanwhile while the
page stays on the same host (`browserFaviconFor`), and shows the Browser's
own icon on another host until the new one comes, or when the file is gone
(a cleared cache).

## New page

A new page (a tile with no address) is Web's own screen, full tile, on the
native applications' background: the tile is open on it, as Files is open on
a folder (`BrowserApp`, `BrowserNewPage`). The launcher's item grows into it,
as into any tile the launcher opens, and a click on a new page's placeholder
opens it. The page it opens keeps it on screen, as it was, until the page's
window comes; the window then shows whole at once beneath it, and it fades
out over the window (see
[a window of its own](native_application.md#a-window-of-its-own)). The
tile's face (a tile grab) draws the same, without input.

- **New page**:
  - top left, the bookmarks button (named *Bookmarks* while there is none),
    then the bookmarks (`browser.bookmarks`) as chips: a click opens one.
    The button turns the new page into the bookmarks page (below);
  - top right, the private switch (*Private*, with the incognito mark), for
    the page about to open; the label toggles it too.
  - in the middle, the search box, flat, with the search engine's menu at
    its start (for a private page, a line above it saying what private
    means). It has the keyboard whenever the tile does, outlined in the
    primary color while it has;
    Enter opens the tile on what was typed (the address entry's rules).
    Below the search box, the top sites (below), unless the page is
    private.
- **Bookmarks page**, full tile in place of the new page: back (or
  Escape) returns to it. The bookmarks, in order, each with its icon (its
  own, else its site's from the top sites), title and address; a handle
  drags one to another place, × removes it. Below, an address and an
  optional title, and *Add* (or Enter): the address follows the address
  entry's rules, so words make a search bookmark; with no title, its
  address names it. An address already there moves to the end.

## Placeholder

A closed Web tile is the regular card (see
[the placeholder card](persistent_window.md#placeholder-card)), over the
page's frosted last frame. With no last frame to frost (a private page), the
card sits on a flat wash of the theme's colors (surface toward primary
container), never on black.

- **A page**:
  - top right, the *Private* switch: the page resumes private, or not;
  - the page's large icon (else the tile's: its favicon, else Web's), and its title (else its address). A search engine's results
    page (`browserSearchOf`) is named by its words instead (its own title is
    a generic line), with the engine's own logo (shipped with the shell) in
    place of the page's icon;
  - below the title, its address, in full with its scheme (`http://` or
    `https://`), with × to forget it (the card is then a new page's,
    private or not as it was). A click makes it a field: Enter opens the tile on
    what was typed (the address entry's rules), Escape or a click outside
    gives the address back;
  - at the bottom, *Click to start*, as on any placeholder: a click on the
    card or Enter resumes. The placeholder stays, its frosted frame
    included, until the page's window comes (the page is built hidden
    meanwhile), so the tile goes from the placeholder to the page in one
    step. The window opens at the tile's size (the shell gives it with
    `browser_open`, the compositor puts it in the window's initial
    configure): its first frame fills the tile, never shows at a size of its
    own first.
- **A new page**: Web's icon and name, the *Private* switch, and an empty
  address (*Search or enter an address*): one typed there opens the tile on
  it; a click on the card opens the new page.

## Top sites

The sites visited in pages that are not private, by origin
(`scheme://host[:port]`), with a frecency score (`BrowserTopSites`): each
visit adds one, and the score halves every 14 days; a site under 0.05 (a
single visit about two months old) is forgotten, and at most 64 are kept.
A visit counts once a page has loaded, once per address; the site keeps its
name (`og:site_name`, else its home page's title) and its icon. They are
saved with the shell's other state (`browser_top_sites`).

A new page offers the eight first: a tile each, the site's icon in a
rounded box (its large icon, else its favicon) and its name (else its host without `www.`); a click opens its
home page, and × (on hover) forgets the site. Nothing shows while none was
visited.

## What a page says of itself

Once a page has loaded, the helper reads its Open Graph and meta tags in a
script world of its own (the page's scripts cannot change what it sees):
`og:site_name`, `og:description` or `description`, and the first paragraph
of 80 characters or more of its `article`/`main` (400 at most). The tile
keeps it with its state; it is forgotten as the next load starts (kept
through a reload of the same address). The placeholder's card no longer
shows the description or the paragraph (the site name still names the top
sites).

## Large icon

WebKit's favicon is made for a tab (16 or 32 pixels, often its own small
mark in a square): the placeholder and the top sites show the site's large
icon instead, when it names one (`src/embedder/browser/page_icon.rs`). The
same script reads the page's `icon` and `apple-touch-icon` links and its web
app manifest's address; the helper then fetches the manifest and tries, in
order:

- an SVG icon (by its type or its `.svg` address);
- the largest picture of at least 96 pixels: an `icon` of a declared size,
  an `apple-touch-icon` (180 pixels without one), a manifest icon whose
  `purpose` is `any` (a maskable or monochrome one is drawn for another
  frame).

The first that downloads (2 MiB at most) and reads as what it claims is
saved next to the favicons, named after its content: an SVG as it is, a
picture as a PNG. Each address is fetched once while the helper runs. The
tile keeps it with its state (`BrowserNativeState.icon`), and keeps the
previous page's while the next one on the same host has not given its own;
a top site keeps its own. An SVG is drawn as it is, a picture with rounded
corners (an `apple-touch-icon` is a full square, which iOS rounds). Without
one, the favicon shows, as before. A private page fetches none.

## Search engine

`browser.searchEngine` (Settings › Browser, or the search box's menu):
DuckDuckGo (the default), Google, Bing, Brave Search, Startpage, Ecosia,
Qwant (`BrowserSearchEngine`). The address entry and the search box search
with it. Each is shown by its logo, its site's own icon, shipped with the
shell (`assets/search_engine_<name>.png`).

## Look

The shell gives the pages its look with its settings (`browser_configure`,
`dark` and `background`):

- its color scheme, always dark (`themeMode` in `monitor.dart`): the pages
  are told so (`prefers-color-scheme: dark`, from GTK's
  `gtk-application-prefer-dark-theme`), and a site with a dark look of its
  own shows it;
- its surface color, the color of the tile: a page's window shows it until
  the page starts to draw (its first load committed), never a white flash
  while it waits. From then on the page is white where it draws nothing, as
  the web expects: a page without a background was written for white, with
  black text by default.

## Cookies and site data

The pages share a session of the Browser's own, under the user's data and
cache (`veshell/browser/`), not WebKit's default folders, which any
WebKitGTK application shares. Its cookies are kept in
`veshell/browser/cookies.sqlite`: a cookie with an expiry outlives the
helper, so sign-ins do; a session cookie ends with the helper.

`browser.cookies` (Settings › Browser) says which cookies the pages accept:

- `all`;
- `noThirdParty` (the default): not those of the other sites a page loads
  from, trackers mostly;
- `none`.

The shell gives its Browser settings to the compositor as it starts and as
they change (`browser_configure`); the compositor keeps them, and gives them
to the helper as it starts, before any page, and as they change. Private
pages follow them too.

## Content blocking

`browser.blockAds` (Settings › Browser, on by default) blocks ads and
trackers with uBlock Origin Lite's network rules (`content_blocker.rs`), for
every page, private ones included.

- **One tile's exception**: the tab's menu offers *Turn off ad blocker in this
  tab*, then *Turn on ad blocker in this tab* (`BrowserBlockAdsMenuItem`,
  absent from a new page and while the setting is off). The page reloads to
  follow. The choice is the tile's (`BrowserNativeState.blockAds`): it holds
  from site to site and across restarts, and a page opened from it in a new
  tile blocks again. Closing a private page forgets it.
- **Lists**: uBlock Origin Lite's default ones (uBlock filters, EasyList,
  EasyPrivacy, uBlock's badware list), as it publishes them already parsed:
  Chrome's declarativeNetRequest rules, one JSON file per list
  (`uBOL-home`, `chromium/rulesets/main/`).
- **Updates**: the helper downloads them as blocking is first on, then every
  day while it runs, each only if it changed (`ETag`). Nothing is
  downloaded while blocking is off. The last good lists stay in the user's
  cache (`veshell/browser/content-blocker/`), with their compiled form
  (about 90 MB), so the pages are filtered offline, and a page opened as the
  helper starts waits for them before it loads.
- **Conversion**: each rule becomes WebKit content rules. An allowing rule
  of any list overrides the blocking rules of all of them, as in Chrome, but
  WebKit's `ignore-previous-rules` only cancels the rules before it in its
  own list: the rules go in one list in the order of their priority,
  blocking before allowing at the same priority. A list holds at most
  150,000 rules: the bulk rules (tens of thousands of ad and tracker
  domains, one WebKit rule each) go in lists of their own, each followed
  by the allowing rules that override them.
- **Left out**, as WebKit cannot express them: regular-expression rules,
  header changes, rules excluding request domains; a redirection to a
  harmless stand-in is a block. A separator (`^`) does not match the end of
  the URL.

## Private pages

A tile's page is private when the toggle was on as it opened
(`BrowserNativeState.private`). Its cookies, cache and storage live in an
ephemeral WebKit session, in memory, dropped with the last private page. Nothing
of it is written down: the tile keeps only the address it opened on, not the
page's address, title, icon or metadata as it goes, not its window's title,
and the compositor stores no last frame of its window. Closing it makes its
tile a new private page. Its tab shows the incognito mark.

## Address entry

On demand, attached below the tile's tab as its menu is, so the tile stays
content-only (`BrowserTabAddressEntry`): `Ctrl+L`, `F6`, or a click on the
selected tab's icon (a second click closes it). It shows the current
address, selected. Enter loads what was typed:

- with a scheme (`https:`, `about:`, `file:`): as typed;
- a host (a dot or a port, no space): after `https://`; `localhost` after
  `http://`;
- anything else: a search (DuckDuckGo, `browserSearchUrl`).

Escape or a click outside closes it, and the page has the keyboard again;
it closes too when another tile is selected.
Enter belongs to the field (an ancestor's activation, such as the
placeholder's card, never takes it). The tab bar takes no keyboard, so the
tile builds the entry, following its tab (`browserTabLinkProvider`).

## Tab

The selected tab of an open page shows previous, next and reload
(`BrowserTabNavigation`) in place of its title; previous and next are
enabled as the page's history allows. The other tabs, and a closed page's,
show the title.

Selecting a tab does not resize it: a page's tab is as wide as its buttons
need, selected or not, open or closed. A longer title is cut (it shows whole on
hover). Only a tab squeezed narrower than its buttons grows to show them while
selected, then shrinks back.

The tab's menu (right click or long press) starts with *Bookmark this page*
(`BrowserBookmarkMenuItem`): the page's address, title and icon go to the
end of the bookmarks; on a page already kept it is *Remove bookmark*. A new
page has neither. The ad blocker's entry follows it
([Content blocking](#content-blocking)).

## Keys

| Key | Action |
| --- | --- |
| `Ctrl+L`, `F6` | Address entry |
| `Alt+Left`, `Alt+Right`, mouse back and forward | Back, forward |
| `F5`, `Ctrl+R` | Reload |

The page's window has the keyboard like any client: the helper takes these
keys before the page does and reports the address entry's
(`address_requested`). The shell's own shortcuts still win.

The mouse's back and forward buttons are `BTN_SIDE` and `BTN_EXTRA`, or
`BTN_BACK` and `BTN_FORWARD` on mice that send those: the compositor gives
every client the latter as the former.

## Links in new tabs

A link followed with the middle button or `Ctrl`, the context menu's *Open
link in new tab* (WebKit's link in a new window, named in the shell's
language: the shell gives the words with each page it opens) open a new
Browser tile right after the page's own, in its workspace, without the
selection: a tab in the background (`new_tile_requested`). It is
private if the page is. The new page has no opener (`window.opener` is
null). It loads at once, at the size of the page that opened it (its tile
is in the same workspace), though nothing shows it: its title, icon and
what it says of itself reach its tile before it is selected
(`BrowserPageState.openUnseen`).

## Dialogs

A `target=_blank` link and `window.open` open a dialog of the tile instead:
a page of the same session, its opener kept (sign-in pop-ups answer to it),
in a window of its own, transient for the page's. It is a tab of the tile's
dialog area with × (`isNativePopup`); it cannot be extracted. Its size is
the one the page asked for, else 1024×768 (WebKit's 100×100 when none is
asked is ignored). Its own new pages follow the same rules; it closes with
the tile's page, or when the page calls `window.close`.

## Compositor side

`src/embedder/browser/`:

- `mod.rs` starts the helper on a Wayland connection the compositor creates
  itself (a socket pair inserted as a client, handed over as
  `WAYLAND_SOCKET`), so it knows which client the helper is, and drives it
  over a second socket (`VESHELL_BROWSER_SOCKET`). The shell's requests
  are `browser_*` platform calls; what it is told of the pages
  (`page_changed`, `address_requested`, `new_tile_requested`) comes on the
  `veshell/browser` channel, which only the Web application listens to.
- `ipc.rs`: one JSON object per line. Requests: open, load, navigate
  (back, forward, reload, stop), block ads or not, close, configure (the shell's settings). Events: the page's state, the address
  entry asked for, a page closed by its window, a page asked for in a new
  tile. Pages are named by their
  tile's uuid.
- Windows and tiles are paired in order: the helper creates the pages'
  windows in the order it is asked, and the compositor gives each new
  toplevel of the helper without a parent to the oldest page waiting for
  one. A toplevel with a parent is a dialog of its parent's tile, under the
  app id `veshell.browser` whatever GTK sets.
- `helper.rs` is the helper: GTK 4 and WebKitGTK on its own main loop. It
  ends when the compositor's socket closes; the compositor sees it end when
  its socket does.

WebKitGTK 6.0, 2.40 or later (pkg-config `webkitgtk-6.0`), and GTK 4 are
required at build time and at run time. Packaging may start the helper
through a wrapper of its own (`VESHELL_BROWSER_HELPER`, run with `browser`),
which gives it what WebKitGTK reads at run time without the session
inheriting it.

## Still to build

- Shell-drawn `alert`/`confirm`/`prompt`, permission requests, HTTP
  authentication, context menus and `<select>` popups, in place of
  WebKitGTK's own.
- Session restore of the back/forward history.
- The favicon in the workspace's icon and the overview's tabs (they show
  the Browser's); web notifications, media sessions; the file chooser as
  Files.
- A URL typed in the overview search opens a Browser tile.
- The shell's fonts followed by the pages.
- Cleaning the cached icons no tile, site or bookmark refers to.
- Content blocking: uBlock Origin Lite's scriptlets (YouTube's ads among
  others) and cosmetic filters as user scripts; an exception per site; the
  optional lists (cookie banners, annoyances).
- The sites' data (cookies, storage) listed in Settings, to remove one or
  all; WebKit's tracking prevention (ITP).
