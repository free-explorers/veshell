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
(a cleared cache). WebKit reads no SVG favicon: a page without one it can
read takes its [large icon](#large-icon) as its favicon.

It stands for the tile wherever the shell shows one: the workspace's icon
([Workspace icons](screen_panel.md#workspace-icons)), the media card and the
page's notifications. The overview's tabs hold no Web tile.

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
    `https://`), with × to empty it, for another address or a search: the
    card is then a new page's, in a tile that keeps its choices (private, ad
    blocker, third-party cookies), its history and its session. A click makes it a field: Enter opens the tile on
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

**One tile's exception**: while the setting is `noThirdParty`, the tab's menu
offers *Allow third-party cookies in this tab*, then *Block third-party cookies
in this tab* (`BrowserThirdPartyCookiesMenuItem`, absent from a new page), for a
site that needs them: one showing its content in a frame of another site,
which it opens with a cookie (WebKitGTK refuses a `Partitioned` cookie as any
other). The choice is the tile's (`BrowserNativeState.thirdPartyCookies`), kept
as the [ad blocker's](#content-blocking) is: from site to site, across
restarts, not by a page opened from it in a new tile, and forgotten as a
private page closes.

WebKit's cookie policy is a session's, not a page's, so the tile has a session
of its own (`tile_session.rs`), kept under `veshell/browser/tiles/<tile>` in
the user's data and cache (in memory for a private page). The other tiles are
as they were: neither their policy nor their cache changes, and what the tile
gives third parties never reaches them.

- **Cookies**: the user stays signed in. The shared session's cookies are
  copied before the page loads, then each follows the other's changes,
  removals included; the shared one wins when both changed. A cookie only the
  tile has goes to the others if it belongs to the site shown (the user signed
  in there); any other is a third party's and stays. What both agreed on is
  kept hashed (`known-cookies.json`), so changes made while the tile was
  closed are followed as it opens; so are the names of its `SameSite=None`
  cookies, which WebKit saves as such but reads again as `Lax`.
- **The rest of the site data** (`localStorage`, IndexedDB, service workers) is
  the tile's own: a site that keeps its sign-in there asks for it again.
- **Switching** makes the page anew, as WebKit gives a page its session once:
  same window, address and history, but what was typed is lost, WebKit's own
  dialogs close, and a page it opened no longer answers to it.
- It goes with the tile and with *Forget this page*, as its
  [history](#back-and-forward) does. Blocking again keeps it, unused.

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
  day while it runs, all at once, each only if it changed (`ETag`); a list
  replaces the last good one only if it parses. Parsing and conversion run
  off the helper's main loop, so the pages keep drawing and taking input
  meanwhile; only WebKit's compilation is asked from it. Nothing is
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

A page showing a login has a key in its tab when the user's password manager
may fill it (see [Password managers](password_managers.md)), before the
downloads; the tab's menu then starts with *Fill the login*. A click in the
login field shows the accounts below it.

The tab's menu (right click or long press) goes on with *Bookmark this page*
(`BrowserBookmarkMenuItem`): the page's address, title and icon go to the
end of the bookmarks; on a page already kept it is *Remove bookmark*. A new
page has neither. The ad blocker's entry follows it
([Content blocking](#content-blocking)), and third-party cookies'
([Cookies and site data](#cookies-and-site-data)), then, on a site answered for good,
*Forget this site's permissions* ([Permissions](#permissions)).

## What a page asks

WebKitGTK draws none of its own dialogs, menus or lists: the helper gives
the shell what a page asks (`asked`, `BrowserAsk`), holds it under a number,
and passes the answer on (`browser_answer`, `BrowserAnswer`). Nothing else
waits meanwhile: the other pages go on. A question goes unanswered, as
refused, when its page leaves, closes or crashes (`ask_withdrawn`).

`BrowserAsksLayer` draws them over the page's tile, in the shell's look:

- **The page's dialogs**: `alert`, `confirm`, `prompt`, and leaving a page
  with changes to lose, as a card over a scrim (`TileQuestion`, which a
  Terminal asking before it closes uses too), named after the site
  (*example.org says*). Enter accepts, Escape refuses. They come one at a
  time.
- **A user name and password** (HTTP Basic, Digest, NTLM, Negotiate; a
  server's or a proxy's), the same way, saying when those given before were
  refused. They are kept until the helper ends, never written down: WebKit
  does not look in the keyring. A certificate is still asked by WebKit.
- **Context menu**: WebKit's entries in the shell's menu, words and icons,
  at the point pressed. Inspecting, spelling and input methods are left
  out. What is copied is set once the page has the keyboard back: only the
  client with the keyboard may. A long press opens it too, and never follows
  the link pressed (`MENU_SCRIPT`: WebKit clicks it as the next one starts).
- **Lists** (`<select>`): the options under their field, at least as wide, the
  chosen one in view, checked, and with the keyboard; a group's name above
  its options.
- **Files to send**: [Files](#files).

A question takes the keyboard only from its own page: one asked by a page
out of view, or in another tile, takes it once its tile has it. The page has
it back once answered.

## Permissions

A site that wants to show notifications, know where the user is, use the
camera or the microphone, or read the clipboard asks in a card at the top of
the tile. The page goes on, with the keyboard, and only a click answers.
*Remember for this site* keeps the answer for the site (its origin): on by
default for notifications only. A remembered answer is given at once, and
told to the pages that look before they ask. They are saved with the shell's
other state (`browser_permissions`); the tab's menu forgets a site's. A
private page is asked every time, and nothing of it is remembered. Sharing the
screen asks nothing here: the portal asks what to share.

## Notifications

A page's notification is a notification of the shell, named after its site,
with its favicon (`browserNotificationsProvider`): it is routed as an
application's ([Notification](notification.md#routing)) and stays in the
history. Opening it brings the tile back and tells the page (`onclick`);
dismissing it does too (`onclose`), not the end of its popup. One the page
closes is closed. A private page's leaves the history with its popup.

## Media

A page that plays sound or video has the overview's media card, as any player
([Media player](media_player.md)): WebKit gives each page an MPRIS player. It
names them after the program (`org.webkit.app-` and the SHA-256 of its path),
not the page: the shell takes a player that starts to play for the page that
started to be heard last (`browserMediaProvider`). The card shows the page's
favicon, and brings its tile to the front.

## Files

A page asking for files to send opens the shell's own file chooser
([Portal file chooser](file_explorer.md#portal-file-chooser)), in the dialog
area of its tile, with the types the page takes. One chooser is open at a
time: another page asking meanwhile gets no file. A file to
[save](#downloads) waits for its turn instead.

## Downloads

What a page downloads goes to the user's downloads, numbered when its name is
taken (`report (2).pdf`): a link that says so, *Save* in the context menu, and
whatever a page goes to that WebKit cannot show or that the server sends as an
attachment.

What the user saves, *Save* in the context menu and *Save page*, asks where
first, in the shell's file chooser over the page: with the file's name, in the
folder last saved in, the downloads at first. Dropping it saves nothing. With
`browser.askDownloadLocation` (Settings › Browser, off by default) every
download does. A name taken there is numbered too: nothing is written over.

*Save page* is in the page's context menu, the tab's menu and under `Ctrl+S`
(the page's own first, should it use it). A web page goes as one `.mhtml` file
holding all it shows, named by its title; an image or a PDF as it is.

The selected tab then has a button before its close button, as does the
selected tab of a page shown
[over another tile](default_applications.md) (`NativeTab.action`): a download
icon ringed with the progress of what is under way, struck out when the last
one failed. It opens the list of what the tile downloaded, the newest first,
with each file's size or progress:

- under way: × cancels it, which removes it and its file;
- finished: a click opens the file in its default application, whose window
  shows [over the page](matching_algorithm.md#dialog-routing), or comes into
  view where it is when the application shows the file in one it had; a saved
  page opens in Web, in a tile of its own. The folder
  button shows it in the [file manager](default_applications.md), over the
  page when that is Files. One deleted or moved since says so;
- failed: it says so, a connection closed before the end of the file included
  (WebKit takes it for the end).

*Clear all* empties the list but for what is under way; the button goes with
the last entry. The list (`BrowserDownloads`) lasts as long as the shell, the
20 latest ended ones kept; a private page's goes as it closes.

A download goes on when its page or its tile closes, and with the last private
page. One that ends while its tile is in view says so below the tab for a few
seconds (`BrowserEndedDownloadNotice`), selected or not, with the same actions
as its entry in the list; the button turns into a check meanwhile. One that
ends out of view is notified, without the
file's name for a private page, its tile gone or not. One under way when the helper stops has
failed.

The helper reports each with `download_changed`, at most four times a second
while it goes on (`src/embedder/browser/downloads.rs`).

## Back and forward

A tile closed, or the shell restarted, reopens its page with the pages before
and after it. The helper keeps them per tile, under the user's data
(`veshell/browser/sessions/<tile>`, readable by the user alone), as each page
finishes loading and as it closes. They go with the tile, and, for tiles that
no longer exist, as the shell starts. A tile opened on another address than the
one it closed on goes there after them. A private page keeps none.

A page that came from a form (an order, a payment) never sends it again as it
opens, nor as its tile changes session: its address is loaded instead
(`never_send_again`), and back or forward passes over the form's answer.

## Keys

| Key | Action |
| --- | --- |
| `Ctrl+L`, `F6` | Address entry |
| `Alt+Left`, `Alt+Right`, mouse back and forward | Back, forward |
| `F5`, `Ctrl+R` | Reload |
| `Ctrl+S` | Save the page |

The page's window has the keyboard like any client: the helper takes these
keys before the page does and reports the address entry's
(`address_requested`). The shell's own shortcuts still win.

The mouse's back and forward buttons are `BTN_SIDE` and `BTN_EXTRA`, or
`BTN_BACK` and `BTN_FORWARD` on mice that send those: the compositor gives
every client the latter as the former.

## Links in new tabs

A link followed with the middle button or `Ctrl`, the context menu's *Open
link in new tab* (WebKit's link in a new window) open a new
Browser tile right after the page's own, in its workspace, without the
selection: a tab in the background (`new_tile_requested`). It is
private if the page is. The new page has no opener (`window.opener` is
null). It loads at once, at the size of the page that opened it (its tile
is in the same workspace), though nothing shows it: its title, icon and
what it says of itself reach its tile before it is selected
(`BrowserPageState.openUnseen`). From a page shown
[over another tile](default_applications.md), it opens in the next tab there.

## Pages opened by a page

A `target=_blank` link and `window.open` open a page like any other, in a tile
of its own shown [over the opener's](default_applications.md#over-the-window-it-came-from)
(`page_opened`, `BrowserOpenedPages`): it has a Web tile's tab and menu, and
*Extract to new tile* gives it a place in the workspace, without loading it
again. From a page itself shown over a tile, it opens in the next tab there.

- It answers to its opener (`window.opener`: sign-in pop-ups), so it is made in
  its opener's process and session: private if it is, blocking ads and taking
  third-party cookies as it does, in the same
  [session of its own](#cookies-and-site-data). Closed then opened again, it is
  a page on its own. That session stays until the last page in it closes, even
  when the opener's tile is removed first.
- The helper names its tile and says so once the page is ready to show; the
  shell makes the tile, which asks for the page's window as any does, at its own
  size: the size the page asked for is ignored.
- `window.close` closes its tile (`page_closed`), as × does: taken out, it goes
  back to its placeholder.
- One opened for a download alone closes. What it downloads before it shows
  anything is its opener's: where to save it is asked over that one, whose list
  has it.
- WebKit gives it its opener's scripts and ad filters. Turning the ad blocker
  on or off in one of them makes it a page of its own, loaded again: the other
  keeps its choice, and neither answers to the other any more.
- What fills a login (its shortcut included) is for the page shown over the
  tile, not the one below.

## Compositor side

`src/embedder/browser/`:

- `mod.rs` starts the helper on a Wayland connection the compositor creates
  itself (a socket pair inserted as a client, handed over as
  `WAYLAND_SOCKET`), so it knows which client the helper is, and drives it
  over a second socket (`VESHELL_BROWSER_SOCKET`). The shell's requests
  are `browser_*` platform calls; what it is told of the pages
  (`page_changed`, `address_requested`, `new_tile_requested`, `asked`,
  `ask_withdrawn`, `notified`, `notification_closed`) comes on the
  `veshell/browser` channel, which only the Web application listens to.
- `ipc.rs`: one JSON object per line. Requests: open, load, navigate
  (back, forward, reload, stop), block ads or not,
  third-party cookies or not, close, configure (the shell's settings and the sites'
  permissions), answer a question, a notification opened or dismissed, forget
  a tile, fill a login, the accounts shown below the login field or not.
  Events: the page's state, the address entry asked for, a page closed
  by its window or by itself, a page asked for in a new tile, a page opened by
  another, a question, a notification,
  and either one withdrawn, where the login field the user clicked in is, a
  key pressed in it for the accounts. Pages are named by their
  tile's uuid.
- Windows and tiles are paired in order: the helper creates the pages'
  windows in the order it is asked, and the compositor gives each new
  toplevel of the helper without a parent to the oldest page waiting for
  one. One opened by another page waits for the shell to ask for it too; closed
  by then, an empty window comes in its place, and goes. A
  toplevel with a parent (WebKit's own dialogs) is a dialog of its parent's tile, under the
  app id `veshell.browser` whatever GTK sets.
- `asks.rs` holds what the pages ask until it is answered; `sessions.rs` keeps
  their back and forward history.
- `tile_session.rs` keeps the session of a tile allowed third-party cookies.
- `logins.rs` finds the login a page shows, says where its field is when the
  user clicks in it, and fills it.
- `helper.rs` is the helper: GTK 4 and WebKitGTK on its own main loop. It
  ends when the compositor's socket closes; the compositor sees it end when
  its socket does.

A crash stays in the tiles:

- A page's web process: its tile shows *This page crashed*, with *Reload*; the
  other tiles go on. (Pages that opened one another may share a process.)
- The helper: every Web tile shows it, since they share the helper (and its
  cookies and sign-ins); reloading one starts it again. The session goes on.
- What the helper leaves half done, such as a menu opened in a window that just
  closed, is dismissed: no client's request may stop the compositor
  (`extra/probe/scenarios/orphan_popups_keep_session.yaml`).

WebKitGTK 6.0, 2.42 or later (pkg-config `webkitgtk-6.0`), and GTK 4 are
required at build time and at run time. Packaging may start the helper
through a wrapper of its own (`VESHELL_BROWSER_HELPER`, run with `browser`),
which gives it what WebKitGTK reads at run time without the session
inheriting it.

## Memory

Each page has a process of its own, often of several hundred megabytes: with
its pages, Web is soon what uses the most memory. When memory runs out
(`src/embedder/application_scope.rs`, `src/embedder/browser/memory.rs`):

- **A page may end, not the session.** The helper, and WebKit's processes with
  it, run in a systemd scope of its own
  (`app-veshell-veshell.browser-<id>.scope`, in `app.slice`): systemd stops a
  unit when the kernel ends one of its processes for lack of memory, and
  `systemd-oomd` ends whole units, so in the compositor's one heavy page took
  the session with it. The scope outlives such an end (`OOMPolicy=continue`,
  systemd 253 or later): the page's tile alone shows *This page crashed*.
- **The compositor goes last.** `veshell.service` has a lower OOM score than
  the applications; what it starts would inherit it, so the helper, the
  terminals' shells, the application a file opens in and the file previews take
  the applications' back. The unit goes on when one of its other processes is
  ended, and asks `systemd-oomd` to pick another. If that one is Xwayland, its
  windows close and it starts again on the same display (`DISPLAY`), up to
  three times a minute.
- **Less is used on a computer with little memory** (less than 10 GiB, so one
  sold with 8): WebKit's limit for a page's process
  (`MemoryPressureSettings`) is a sixth of the computer's memory instead of
  3 GiB (it starts to free what it can do without at a third of the limit, and
  gives up all it can at half); and the pages a tile left are not kept alive
  for back and forward, which load them again.

The helper starts as `veshell application <scope> <command>`, which moves its
own process to the scope, then becomes the command. When there is no scope to
have (no systemd user manager on the user's bus, or one that refuses or does not answer within
five seconds), it starts all the same, with the compositor. As the scope is not
part of the compositor's unit, the session's teardown stops it
(`veshell-session-stop`): a helper that hangs does not outlive the session with
the profile's files open.

## Still to build

- The new page merged into the launcher, with the bookmarks and the top sites
  (see [ApplicationLauncherTileable](application_launcher.md#still-to-build)).
- *Private* as an option of any tile (see [Tile options](tile_options.md)): a
  private page keeps the bookmark it was launched on.
- Asking where to save a download; resuming one that failed.
- A URL typed in the overview search opens a Browser tile.
- The shell's fonts followed by the pages.
- Cleaning the cached icons no tile, site or bookmark refers to.
- Content blocking: uBlock Origin Lite's scriptlets (YouTube's ads among
  others) and cosmetic filters as user scripts; an exception per site; the
  optional lists (cookie banners, annoyances).
- The sites' data (cookies, storage) listed in Settings, to remove one or
  all; WebKit's tracking prevention (ITP).
