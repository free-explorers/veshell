# NativeApplication

## Description

A native application is drawn by the shell itself (in Flutter) instead of
running as a Wayland client. Each of its windows is a regular
[ApplicationTile](application_tile.md) tile, so tiling, workspaces, tile
grab, splits, the overview and the open-application counts apply to it
unchanged. What it adds over a Wayland client is an **exact** resume: the tile
holds the application's state itself, instead of a matched or guessed resume
context.

The applications are listed in `nativeApplications`
(`native_app/native_applications.dart`), the one place that names them:

| App | App id | State key | State |
| --- | --- | --- | --- |
| [Files](file_explorer.md) | `veshell.files` | `files` | folder, selected entry, scroll position |
| [Terminal](terminal.md) | `veshell.terminal` | `terminal` | working directory (content and history: kept by the compositor under the tile's uuid) |
| [Web](browser.md) | `veshell.browser` | `browser` | address, page title |

## Contract

Each application implements `NativeApplication<S>`
(`native_app/native_application.dart`) in its own folder (`files_app/`,
`terminal_app/`, `browser_app/`). The tile, its placeholder, its tab, the
launchers and the window manager know an application only through it: none
of them names one, and no application imports another: what two of them
use lives in a shared module (`file_explorer/` for files: Terminal takes
dropped files through it). Adding an application is a new folder and one line in
`nativeApplications`. Every member with a body is optional; its default is
what a tile does without it.

- **Identity**: its app id, desktop entry (name, keywords, categories) and
  icon (`iconName`, drawn from `iconAsset`); and its group in the settings
  (`settings`: Web's search engine, ad blocking and cookies), stored under
  its `stateKey` in the settings file.
- **State**: `S`, its own value class (freezed, JSON), stored under its
  `stateKey`; its initial state; the state that opens a folder, for one
  that opens folders (`stateForDirectory`: Files' *Open a terminal here*
  finds the terminal emulator this way); what it opens for the other
  applications (`defaultFor`, `stateForUri`: see
  [Default applications](default_applications.md)); and its tile's `title`.
- **Content**: `buildContent`, the application open in a `NativeTile` (its
  id, focus node, selection, and whether it is a mirror); and, for one
  whose content is a window of its own (Web), `waitsForWindow` and
  `wrapWindow` (see below).
- **Keyboard**: the shell's hotkeys win over every key listener of the
  content, which is built under `ShellHotkeysFirst` (see
  [Navigation](navigation.md#hotkeys-win-over-applications)).
- **Placeholder**: `placeholder` fills the card's slots
  (`NativePlaceholder`: icon, title, actions, input).
- **Icon and media**: `icon`, what the tile shows in place of the
  application's icon (a page's favicon), and `iconKey`, which tells two of them
  apart in their workspace's icon; `tileOfPlayer`, the tile a media player is
  of (a page's), for the media card to show and reveal.
- **Tab**: a live title (what a Terminal runs), a progress ring (a copy, a
  page loading), and `tab` (`NativeTab`: a click on the selected tab's
  icon, a label in place of the title and the room it needs, a wrapper around the tab,
  a button before its close button); an
  `overlay` over the selected tile; entries in the tile's menu; and
  `onDeselected`.
- **Lifecycle**: `start` (once, with the shell), `confirmClose` (a Terminal
  running a program asks first), `onClose`, `withPrivacy` and
  `onPrivacyChanged` (what a [private tile](tile_options.md#private) changes in
  its state and in what it runs), `onRemove`, and `closeOrphanWindow` (a
  window of its own whose tile is gone).

## Model

- What a tile holds is its `source`, a sealed `TileSource`: a
  `ClientSource` (the custom exec, resume context, display mode and the
  runtime state of its launch) or a `NativeSource`. A tile keeps its kind of
  source for its whole life; `ApplicationTile.client` and
  `ApplicationTile.native` give the one it holds.
- `NativeSource.state` (`NativeState`, the application's own state) is the
  tile's persisted state. It is stored with its application's state key
  (`NativeStateConverter`, under `runtimeType`), which finds the application
  that reads it back. The source of an application the shell no longer has
  reads back as a client source (`TileSourceConverter`): the tile keeps its
  place and its app id.
- `NativeSource.isOpen` tells whether the native tile is open (live) or shown
  as its placeholder. It is runtime-only, like `metaWindowId`: tiles restore
  closed after a restart, as every other tile does.
- `ApplicationTile.isOpen` is true for a tile showing a Wayland window or an
  open native application; the tab and the opening transition follow it.
- The persisted schema is version 4 (`PersistenceStore.persistentWindow`):
  the v2 → v3 migration marks every older tile as non-native, and v3 → v4
  moves what the tile holds under `source` (`kind` `client` or `native`).

## Launching

- Each application has a built-in desktop entry under its app id (name and
  keywords from the shell's catalog, an icon the shell draws itself, the
  same whatever the icon theme (in two tones of the primary color), no
  `Exec`),
  merged into `localizedDesktopEntries`. The launchers, the search, the icons
  and the launch history treat it like any installed application, and an
  installed file with the same id cannot replace it.
- Picking it in the tiled launcher creates a tile with the application's
  initial state, already open and named by it: there is no process to wait
  for. The launcher item's card grows into the whole tile, showing the
  application open in it, as for any application the launcher starts (see
  [the launcher](application_launcher.md)). The launcher does not list Web: it
  creates its tiles already on a page, as Files' on a bookmarked folder.
- Picking it in the overview, which opens other applications as ephemeral
  windows, opens a tile in the screen's selected workspace instead and hides
  the overview.

## Lifecycle

- **Open**: `launchSelf` (a click on the placeholder) opens the
  `NativeSource`.
  Nothing is started, so there is no launch to track, time out or record.
- **State**: the application writes its state through
  `ApplicationTileState.updateNativeState`, which persists it and keeps the
  tile's title in step (`NativeApplication.title`, e.g. `~/Documents` for
  Files), so the tab and the placeholder name what the tile reopens on. A
  window of its own never names the tile: its application does.
- **Off screen**: an open native tile stays built when it leaves the
  screen (another tile shown in its place, the row scrolled), as the
  workspaces do (`SlidingContainer.keepsPageAlive`): the application is its
  widgets, so coming back finds it as it was (selection, listings, decoded
  pictures, a running terminal) instead of starting over. Off screen it is
  neither laid out nor painted, and its animations stop. A client's tile
  needs no such thing: its window lives in its own process. Every page of
  the row is wrapped the same way whether it is kept alive or not, so a tile
  that opens or closes keeps its state, and with it its opening and closing
  animations, instead of being built anew.
- **Close**: the close actions (tab button, middle click, menu, shortcut)
  return an open native tile to its placeholder, with what its application
  keeps of its state, once the application lets it (`confirmClose`). A close
  on a closed tile removes it, as for any tile.
- **Display mode**: a native application is always maximized. Floating,
  fullscreen and game only make sense for a client, so the tile's tab, menu
  and placeholder offer no mode: only a `ClientSource` has one,
  `ApplicationTile.displayMode` is maximized for a native tile, and
  `setDisplayMode` ignores one.
- **Matching**: native tiles are left out of `windowsAvailableForMatching`, so
  no Wayland window is ever matched to one. A tile not restored yet is left
  out too, and the list is made again once it is. An application's own
  windows (Web's pages) are the one exception to "no window": the compositor
  tags each with its tile, and the shell attaches it there directly
  ([Web](browser.md)).
- **Over another tile**: one opened for another application, or a page a page
  opened, shows in that one's dialog area, without a place in the workspace until it is extracted
  (see [Default applications](default_applications.md)).
- **Drawn again**: the tile's face (`TileFace`) draws an open
  application again from its state (`NativeTile.isMirror`), without input;
  one whose content lives outside the shell (a Web page) opens nothing of
  its own.
- **Running**: `ApplicationTile.isOpen` (a client or an open native
  application) is what counts as running: the open-application counts, and
  the tile's face (`TileFace`, drawn by the tile grab and the removal ghost),
  which draws an open native application again from its state, without
  focus, since it has no buffer to copy.

## A window of its own

An application whose content is a window of its own (Web: each page is a
window of its helper process) says so with `waitsForWindow`: while the open
tile waits for that window, the tile keeps what it showed. Opened from its
content (a page typed in Web's new page), the content stays on screen as it
was; the window then shows whole at once beneath it, and the content fades
out over it (`WindowOpenTransition.crossFades`). Opened from its placeholder
(a page resumed), the placeholder stays, while the content is built unseen to
open the window; the card then opens onto the window. The window is shown
with what the application draws over it (`wrapWindow`).

The compositor starts such a process itself, on a Wayland connection of its
own (a socket pair, whose credentials are the compositor's), and names the
client as it inserts it (`ClientIdentity`: its process and app id). Window
creation reads that identity, whatever the application: its windows carry
its process and app id, whatever the toolkit sets. The application's one
step of its own is which tile a new parentless window is the content of, and
at what size (`State::native_window_for`).

## Closing animation and preview

A native tile closes like a Wayland window (see
[ApplicationTile](application_tile.md#opening-and-closing)): the tile's frame
is captured synchronously as the close is requested, and wraps back into the
placeholder's card. While open, the tile stands for a window under the id
`native:<uuid>`, which no Wayland window can have, so the closing machinery is
the same. Opening plays the window's opening transition: a native tile only
opens through its own launch (it never waits for a surface, nor has its
window replaced), so its placeholder always counts as a launch in progress.

The same capture is stored as `window_previews/<uuid>.png`, baked in Dart
exactly as the compositor bakes a Wayland window's preview (averaged down to
one pixel per frost sigma, blurred by one more pixel, un-premultiplied), on a
background isolate, readable by the user only, with a layout that fills the
tile. A blank frame keeps the previous preview.

A tile that is private or not persistent has none
(`ApplicationTileState.keepsPreview`): the shell stores no capture, and does
not bind the application's own window to the tile's preview. The compositor
refuses on its own too: the window of a private page is marked
(`NativeWindow::no_preview`), and its last frame is never written, whatever
the shell asks.

## Background

An open native application lies on the darkest surface of the theme
(`surfaceContainerLowest`): Files' window, the Terminal's palette background,
Web's new page. The shell around it (the tab bar, the side rail) keeps the
surface color, so the application reads as a panel set into the shell, and
Files' lighter panels (its parent column) stand out from it.

## Placeholder

A closed native tile's placeholder is the regular card (see
[the placeholder card](application_tile.md#placeholder-card)), whose slots
its application fills (`NativeApplication.placeholder`). Its input names its
state and changes it: the folder Files shows, the directory Terminal starts
in (`DirectoryInput`: `~` for the home directory; a folder that is not there
is refused), a Web page's address. Its call to action is *Click to start*,
as on any card, the input naming where. It has no exec editor, no launch recording and no "forget saved
context": the state is the application's, not a guess. The tile's menu hides
the execution logs for the same reason.

## Limits

- Drag & drop from a native application into a Wayland client goes through a
  compositor-owned drag (see [Files](file_explorer.md#drag--drop)); a drop
  from a client into a native application is still to build.
