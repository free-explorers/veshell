# NativeApplication

## Description

A native application is drawn by the shell itself (in Flutter) instead of
running as a Wayland client. Each of its windows is a regular
[PersistentWindow](persistent_window.md) tile, so tiling, workspaces, tile
grab, splits, the overview and the open-application counts apply to it
unchanged. What it adds over a Wayland client is an **exact** resume: the tile
holds the application's state itself, instead of a matched or guessed resume
context.

The applications are listed in `NativeApp`:

| App | App id | State |
| --- | --- | --- |
| [Files](file_explorer.md) | `veshell.files` | folder, selected entry, scroll position |

The Terminal and the Browser are to follow on the same foundation.

## Model

- `PersistentWindow.nativeState` (`NativeState`, a sealed union with one
  variant per application) is the tile's persisted state, `null` for a tile
  that shows a Wayland client. A tile is native for its whole life.
- `PersistentWindow.isNativeOpen` tells whether the native tile is open (live)
  or shown as its placeholder. It is runtime-only, like `metaWindowId`: tiles
  restore closed after a restart, as every other tile does.
- `PersistentWindow.isOpen` is true for a tile showing a Wayland window or an
  open native application; the tab and the opening transition follow it.
- The persisted schema is version 3 (`PersistenceStore.persistentWindow`); the
  v2 → v3 migration marks every older tile as non-native.

## Launching

- Each application has a built-in desktop entry under its app id (name and
  keywords from the shell's catalog, an icon the shell draws itself, the
  same whatever the icon theme (Files: the Material folder, in the primary
  color), no `Exec`),
  merged into `localizedDesktopEntries`. The launchers, the search, the icons
  and the launch history treat it like any installed application, and an
  installed file with the same id cannot replace it.
- Picking it in the tiled launcher creates a tile with the application's
  initial state (`initialNativeState`), already open: there is no process to
  wait for.
- Picking it in the overview, which opens other applications as ephemeral
  windows, opens a tile in the screen's selected workspace instead and hides
  the overview.

## Lifecycle

- **Open**: `launchSelf` (a click on the placeholder) sets `isNativeOpen`.
  Nothing is started, so there is no launch to track, time out or record.
- **State**: the application writes its state through
  `PersistentWindowState.updateNativeState`, which persists it and keeps the
  tile's title in step (`nativeStateSummary`, e.g. `~/Documents` for Files),
  so the tab and the placeholder name what the tile reopens on.
- **Off screen**: an open native tile stays built when it leaves the
  screen (another tile shown in its place, the row scrolled), as the
  workspaces do (`SlidingContainer.keepsPageAlive`): the application is its
  widgets, so coming back finds it as it was (selection, listings, decoded
  pictures, a running terminal) instead of starting over. Off screen it is
  neither laid out nor painted, and its animations stop. A client's tile
  needs no such thing: its window lives in its own process.
- **Close**: the close actions (tab button, middle click, menu, shortcut)
  return an open native tile to its placeholder, the state kept. A close on a
  closed tile removes it, as for any tile.
- **Display mode**: a native application is always maximized. Floating,
  fullscreen and game only make sense for a client, so the tile's menu and
  the placeholder offer no mode, `setDisplayMode` ignores one, and a tile
  saved in another mode is restored maximized.
- **Matching**: native tiles are left out of `windowsAvailableForMatching`, so
  no Wayland window ever lands in one; they hold no `metaWindowId`. A tile not
  restored yet is left out too, and the list is made again once it is.
- **Running**: `PersistentWindow.isOpen` (a client or an open native
  application) is what counts as running: the open-application counts, and
  the tile's face (`TileFace`, drawn by the tile grab and the removal ghost),
  which draws an open native application again from its state, without
  focus, since it has no buffer to copy.

## Closing animation and preview

A native tile closes like a Wayland window (see
[PersistentWindow](persistent_window.md#opening-and-closing)): the tile's frame
is captured synchronously as the close is requested, and wraps back into the
placeholder's card. While open, the tile stands for a window under the id
`native:<uuid>`, which no Wayland window can have, so the closing machinery is
the same.

The same capture is stored as `window_previews/<uuid>.png`, baked in Dart
exactly as the compositor bakes a Wayland window's preview (averaged down to
one pixel per frost sigma, blurred by one more pixel, un-premultiplied), on a
background isolate, readable by the user only, with a layout that fills the
tile. A blank frame keeps the previous preview.

## Placeholder

A closed native tile's placeholder names its state (*Resume ~/Documents*). It
has no exec editor, no launch recording and no "forget saved context": the
state is the application's, not a guess. The tile's menu hides the execution
logs for the same reason.

## Limits

- Drag & drop from a native application into a Wayland client goes through a
  compositor-owned drag (see [Files](file_explorer.md#drag--drop)); a drop
  from a client into a native application is still to build.
