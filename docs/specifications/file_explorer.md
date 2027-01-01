# Files

## Description

Files is the shell's file manager: a [native application](native_application.md)
whose windows are tiles. It is drawn by the shell and uses only `dart:io`: no
Rust, and **no GIO dependency** (trash, volumes and network shares, if they
come, are implemented directly or stay out of scope).

The same building blocks (listing, sorting and filtering, view options,
breadcrumb, icons, preview) also serve the overview's Files search mode and the
portal file chooser, described at the end. The overview's pane was a
deliberately minimal single list, to match the overview's other result lists;
that constraint does not apply to the application.

Code: `src/shell/lib/files_app/` (the application: `FilesController` does
what a tile does, picking, renaming, the operations and the keys, and the
widgets lay it out),
`src/shell/lib/file_explorer/` (what the application, the file chooser and
the rest of the shell share: the listing, view options, file operations,
places, and dragging files to and from windows),
`src/shell/lib/file_preview/` (previews).

## Tile

- Files is listed as an application (`veshell.files`, *Files*). Picking it
  opens a tile in `$HOME`; several can be open at once, each with its own
  state.
- The tile's state is `FilesNativeState`: the current folder, the selected
  entry (by path) and the current list's scroll position. Every move writes
  it to the tile, so:
  - closed, the tile keeps it and reopens exactly there on click (its card
    names the folder, `~/Documents`);
  - the tab shows the current folder (`~` for the home directory);
  - resizing or moving the tile never loses the position, whatever layout it
    switches to.
- Closing captures a frosted preview of the tile, shown by its placeholder.
- A twin-panel layout is not built in: two Files tiles in a split cover it.

## Layout

The layout follows the **tile's** width, not the screen's
(`filesLayoutFor`):

| Tile width | Layout |
|---|---|
| Narrow (< 600) | The current folder alone. A file's preview opens full-tile over it, with a back arrow (or `Esc`). |
| Medium (600–1000) | Current folder + preview. |
| Wide (≥ 1000) | Parent folder + current folder + preview. |

In the medium and wide layouts the preview takes **half the tile** until its
divider is dragged; the share dragged to is kept with the tile, and a double
click on the divider brings back the half. The lists keep at least 240 px
(420 px for the two columns), the preview 280 px.

**What is selected is the target of the click.** A file clicked is selected
and previewed; a folder clicked (in either column, the breadcrumb, up) is
shown and previewed itself, nothing selected inside it. No entry is ever
picked for the user. The parent column's context menu is an exception: it
acts on its entry in place, without selecting it.

**The keyboard keeps a place instead**: a folder entered with `→` or
`Enter` selects its first entry once listed, and going up with `←` or
`Backspace` selects the folder left, so the keys go on from there.

A toolbar runs across the top: up, the breadcrumb (as in the
overview, a `Home` crumb for paths under `$HOME`) and the
[view options](#view-options).

- **Parent column** (wide): narrower context on a lower surface, the current
  folder highlighted in it, no details line.
  - A **folder** (a sibling of the current one) is shown in the middle column
    at once; the parent column stays.
  - A **file** makes the parent the current folder, with that file selected.
- **Current column**: always the middle one, the selected entry filled.
  - A **folder** is entered at once.
  - A **file** is selected and previewed; activating it again opens it with
    its default application. In the narrow layout a tap selects it and opens
    the full-tile preview.
  - A folder just entered selects nothing: its entries are listed and the
    preview shows the folder itself. The keyboard starts from its first
    entry (`↓` or `↑`). Going up with the mouse is the same: the parent
    arrived in selects nothing and previews itself. The keyboard keeps a
    place instead (see above).
- **Preview** (of the selected entry, or of the folder shown when none is):
  - a file shows its content preview
    ([`design/file_preview.md`](../design/file_preview.md)) under its name
    and an **Open** action, on the pane itself: no frame or filled bar
    around it;
  - a pencil by the entry's name renames it there, the name becoming a
    field in the header (F2 and the context menu still rename in the list);
    none in a trash, at the Places level, nor for the folder shown itself;
  - the header also holds the actions on the entry selected, as the
    selection bar has them: cut, copy, move to the trash; in the trash
    restore, copy and delete for good; in a trashed folder copy alone; none
    at the Places level, nor for the folder shown itself. Those the header
    has no room for are in a *More* menu;
  - a folder is shown as a **slideshow** of its files: one file's content
    preview, as if it were selected, its name and place (*3 / 12*) under it
    between *Previous* and *Next*, and a strip of thumbnails along the
    bottom. It starts from the first file, in the list's order, and only
    moves when asked. A thumbnail clicked shows its file; a wheel scrolls
    the strip. A thumbnail is an image itself, an SVG, a video's frame, a
    PDF's first page, a song's cover, a converted TIFF (`veshell preview
    thumbnail-<kind>`, 256 px, cached, two made at once, only those in
    view); any other file shows its type icon. A single file has no strip;
  - the slideshow is for looking, not for managing files: sub-folders are
    left out of it, it changes neither the selection nor the folder, and
    nothing is dragged from it or dropped on it. A folder holding only
    folders shows its icon and how many items it has.
- **Density** follows the last pointer: 56 px rows under touch (Material's 48
  dp minimum target and room), 40 px under a mouse or a touchpad; the
  toolbar buttons follow too.

## Keyboard

The keyboard always acts on the current column, whatever the layout:

| Key | Action |
|---|---|
| `↑` / `↓` | Move the selection (clamped, kept in view) |
| `→` | Enter the selected folder, its first entry selected |
| `Enter` | Enter the selected folder, or open the selected file |
| `←` / `Backspace` | Go up, selecting the folder left |
| `Shift+↑` / `Shift+↓` | Extend the selection from its anchor |
| `Ctrl+A` | Select every entry of the folder |
| `Ctrl+C` / `Ctrl+Insert` | Copy the selection |
| `Ctrl+X` | Cut the selection |
| `Ctrl+V` / `Shift+Insert` | Paste into the current folder |
| `F2` | Rename the selected entry in place |
| `Delete` | Move the selection to the trash |
| `Ctrl+Shift+N` | New folder, named in place |
| `Ctrl+Z` | Undo the last operation |
| `Esc` | Drop the extra picks, else close the narrow layout's preview |
| `Space` | Play or pause the video or song previewed, a folder's slide included |

An operation runs once per press, never on a key repeat. `Shift+Delete` is
not mapped: file managers use it to delete for good, which Files never does.
A key pressed with `Super` is left to the shell: `Super+Arrow` moves between
tiles and workspaces, as from any other tile.
While a name is edited in place, the field takes every key.

## Selection

The selected entry (the tile's persisted `selectedPath`) is the cursor the
keyboard moves. `Ctrl`+click adds or removes an entry, `Shift`+click or
`Shift`+arrow marks the range from the anchor (the last entry picked), and the
operations act on every picked entry; a plain click or arrow drops the extra
picks. The picks are not persisted and a move to another folder drops them.
With several picked, the preview pane counts them instead of previewing one.

Under touch, a **long press** starts the selection mode (the Android model):
the rows show check boxes, a tap toggles an entry instead of opening it, and
the toolbar gives way to the selection's bar (close, the count, select all,
cut, copy, rename for one entry, move to trash). The mode ends with its last
pick, on close, on `Esc` or on a move to another folder.

## Drag & drop

Entries are dragged at once with a mouse, after a long press with a finger or
a stylus (a short drag scrolls the list). A drag carries the picks the entry
belongs to, else the entry alone, shown under the pointer as a chip (a name,
or a count).

- **Targets**: a folder row of the current or parent column, or a column beside its rows (the folder it lists),
  in this tile or any other Files tile. A target is outlined while a drop
  would land there; a folder never takes itself or its insides, and entries
  are never dropped back where they all are.
- **Spring-loaded folders**: a drag held over a folder row for
  `filesSpringLoadDelay` opens it, so a drop can go deeper than what is in
  view.
- **Copy or move**: `Ctrl` copies, `Shift` moves; otherwise a drop moves on
  the same filesystem and copies to another one (mount points from
  `/proc/self/mountinfo`), as file managers do. The drop runs as an
  operation of the target tile, with its bar, conflicts and undo.
- **Into a client**: over an application's window, a mouse drag is carried
  into it as a Wayland drag and drop whose source is the compositor
  (`src/embedder/files_drag.rs`), offered as `x-special/gnome-copied-files`,
  `text/uri-list` and the paths as text, with the copy action only (the shell
  never removes what a client says it moved). The release drops it; leaving
  the window, or the window going away under it, takes it back. Surfaces take the drag through
  `FilesClientDropTarget`, inside the surface's `DeferPointer` (a target
  around it would be skipped by the deferred hit test). A touch drag stays in
  the shell, and a drag from a client onto a Files tile is not taken yet: the
  compositor would have to offer the shell's own areas as drop targets.

## File operations

Files copies, moves, renames, creates folders and trashes. Each operation runs
on an isolate of its own (`file_operation_runner.dart`), so a large tree never
blocks a frame, and reports its progress in bytes a few times a second.

- **Copy** keeps permissions, modification times and symbolic links (copied
  as links). A copy into its own folder keeps both (`name (2).ext`).
- **Move** is a rename; across filesystems, a copy then a removal of the
  original. A folder cannot go inside itself.
- **New folder** creates *Untitled folder* (numbered when taken), selects it
  and edits its name in place. **Rename** edits the name in place (`F2`, the
  menu), the stem selected without the extension; it never replaces an entry.
  `Enter` or a click elsewhere renames, `Escape` keeps the name. A click in
  the field places the cursor (the tile does not take the keyboard from it),
  and the click that ends an edit selects or opens nothing.
- **Trash** follows the freedesktop trash specification without GIO: the
  entry goes to `$XDG_DATA_HOME/Trash/files`, its `.trashinfo` (escaped path,
  local deletion time) to `info/`, written first and exclusively. An entry on
  another filesystem goes to its top directory's trash (`.Trash/<uid>` when
  the shared `.Trash` is a sticky directory, else `.Trash-<uid>`), its top
  directory read from `/proc/self/mountinfo`. Nothing is ever deleted for
  good. Nothing is selected after it: no other entry takes its place. The
  entries trashed (as those restored or deleted for good) stay dimmed, past
  clicking, until their folder is listed again without them; back as they
  were if it fails or is cancelled.
- **Conflicts**: a paste whose names the folder already holds asks in the
  tile's bar, one name at a time: *Replace* (the existing entry goes to the
  trash), *Keep both* or *Skip*, with *Apply to all* when more follow.
- **Undo** (`Ctrl+Z`, or the bar's *Undo*): every operation records what it
  changed, even when stopped half-way, and an undo applies the inverses in
  reverse order: moves back, restores from the trash, and trashes copies and
  new folders. One level, per tile.

The tile's bottom bar shows its operations, one row each: a conflict to
resolve, the progress with *Cancel* (a cancelled copy removes its unfinished
entry; what is done stays undoable), a failure naming the entry, and a done
operation with its *Undo* for five seconds; only the last operation keeps its
row, being the only one to undo. While a copy, a move or a trash runs, the
tile's tab rings its icon with the progress. When one ends while its tile is
out of view, a notification says so and brings the tile back when opened
(`NotificationManager.notifyForTile`). The operations belong to the tile
(`filesTasksProvider`), not to its widgets: they go on while the tile is
closed. The listings they change are listed again at once, without waiting for
the watcher's quiet time, and what they leave in the folder is selected.

## Clipboard

The clipboard is the compositor's, shared with every application. Copied or
cut files are offered as `x-special/gnome-copied-files` (`copy`/`cut`, then
one URI per line), `text/uri-list`, KDE's `application/x-kde-cutselection`
when cut, and their paths as text. A paste reads
`x-special/gnome-copied-files`, else `text/uri-list` (cut when KDE marks it
so), and keeps the local `file://` URIs: files copied in another file manager
paste in Files, and the other way round. A cut is moved by its paste, once:
the clipboard then holds the files where they landed, as a copy (unless
something else was copied meanwhile). The shell's own text fields paste
copied files as their paths.

Nothing moves before the paste, so a copy or a cut is told in the tile's
bottom bar instead: *N items copied (cut), ready to paste*, with **Paste**
into the folder shown (none in a trash or at the Places level) and a close
button. It goes after 5 seconds, or when a paste starts, whose progress then
shows in the same bar.

## Places

There is no places menu: the places are the level above the roots, reached
by going up. `/`, the home, the trash and the places outside the home are
**roots**: going up from one of them leads to the **Places level**
(`filesPlacesPath`), so at `~` the parent
column lists the places with Home picked rather than `/home`. Below a root,
up is the folder's parent as usual (`/home` still goes up to `/`).

The Places level lists, in this order:

- `/`, the home and the trash (`$XDG_DATA_HOME/Trash/files`, created when
  entered if needed);
- the GTK bookmarks (`gtk-3.0/bookmarks`) outside the home, local ones only,
  with their labels (the [launcher](application_launcher.md) lists them all,
  adds, renames and removes them);
- the volumes a user keeps files on (removable, or mounted under `/media`
  or `/run/media`) outside the home. The mounted ones come from
  `/proc/self/mountinfo`; the ones UDisks2 can mount are listed only while
  the level is shown (the Helm's volume reading polls), and entering one
  mounts it, then shows its mount point (`filesVolumePrefix`).

The level is only gone through: up is disabled there, and nothing is
copied, renamed, trashed, made or dropped in it, and no entry is dragged
from it. Its tab and breadcrumb read *Places*. The places are read again
each time the level is shown.

A place's folder keeps an icon of its own wherever it is listed
(`FilesEntryIcon`): the home, the user's folders of `user-dirs.dirs` (desktop,
documents, downloads, music, pictures, videos, templates, public), the
bookmarks, the trash, `/` and the volumes.

The portal file chooser, which has no columns, keeps a places menu beside
its search (`FilesPlacesMenu`).

## Trash

In a trash's `files/` folder (the home trash, or a `.Trash-<uid>` /
`.Trash/<uid>` of a top directory), entries restore and delete for good
instead of going to the trash:

- **Restore** (menu, selection bar) puts an entry back where its
  `.trashinfo` says (a path relative to the top directory for a top
  directory's trash), beside it under a free name when taken again, and
  removes the info; it is undoable (the entry goes back to the trash).
- **Delete forever** (`Delete`, menu, selection bar) and **Empty trash**
  (toolbar, menu) ask first, in the tile's bar: they are the only operations
  that cannot be undone, and they only ever delete entries of a trash (with
  their info), whatever is asked.
- Cut, paste, rename, new folder and drops are off there.
- Inside a trashed folder, entries are only opened and copied out: nothing
  is made, moved, renamed, trashed or deleted there, and no drag or drop
  goes in or out (each trash entry goes with its `.trashinfo`). Nothing is
  ever dropped into a trash, from any tile.

A *Replace* never trashes a folder that holds the source being moved or
copied there; that entry fails as already taken. A copy only ever removes an
unfinished entry it made itself: a target someone else creates meanwhile is
left alone.

## Context menu

A right click on an entry selects it (unless it is already picked) and opens
*Open*, *Cut*, *Copy*, *Paste*, *Rename* and *Move to trash*, each with its
shortcut; on the folder beside the entries, *New folder*, *Paste*, *Select
all* and *Undo*. A folder's menu, and the menu beside the entries (outside
the Places level), also offer *Open a terminal here*: a
[Terminal](terminal.md) tile in that folder, next to this one.

A right click on an entry of the parent column opens its menu where it is:
the actions are for that entry alone (paste goes into its folder, rename
edits it in place in the parent column), and neither the folder shown nor
the selection move. The menu shows no shortcuts there: the keyboard acts on
the selection of the folder shown. Trashing or deleting the folder shown
goes to its parent once it is done; renaming it (or a folder holding it)
follows it to its new name. The Places level has no menu.
A press anywhere outside the open menu, in the columns too, only closes it.

## Navigation

All moves go through `FilesNavigation.goTo` (pure, on the state), so the
selection and the scroll position follow the same rules:

- there is no back/forward history: going up, the breadcrumb and the parent
  column cover moving around a tree, and a tile reopens where it was;
- a click that moves to another folder, down or up (the breadcrumb
  included), selects nothing there: the folder's own preview shows until an
  entry is picked; the keyboard selects the first entry going down and the
  folder left going up;
- the scroll position is reset on a move and recorded when a scroll ends.

## Sliding transitions

The panes slide with the navigation, its direction taken from the folders'
depth (`filesNavigationDirection`):

- deeper (entering a folder): the panes slide out to the left and the new
  ones come in from the right;
- shallower (up, an ancestor from the breadcrumb): the reverse;
- same depth (a sibling from the parent column, such as the home and the
  trash, which are siblings under the Places level whatever their paths):
  nothing slides, only the contents change;
- the narrow layout's preview slides in from the right and out again;
- the preview's content changes in place, without a fade.

In the wide layout the parent and current columns slide together as one
group. Everything is instant with the shell's animations disabled.

## Refresh

A listed folder is watched (`Directory.watch`, inotify) while it is shown, in
the application, the overview and the chooser alike: a change by any program
lists it again after 300 ms of quiet, without a loading state.

## View options

Persisted in `settings.json` under `files` (the shell Settings list them under
**Files** too) and shared by every Files tile, the overview's Files pane and
the portal file chooser:

| Key | Default | Meaning |
| --- | --- | --- |
| `showHidden` | `false` | List dotfiles. |
| `sortBy` | `name` | `name` (natural, case-insensitive: `file2` before `file10`), `modified`, `size` (folders keep their name order) or `type` (broad type, then extension). Ties fall back to the name. |
| `sortDescending` | `false` | Reverse the order. |
| `foldersFirst` | `true` | Folders before files whatever the sort; reversing applies within each group. |
| `showDetails` | `false` | Two-line rows with size/type and date; off gives the regular one-line rows. |

## Listing model

`FileExplorerState` (Freezed) describes the pane:

- `DirectoryPath path` — the directory currently listed.
- `String filterText` — the live filter from the shared search input.
- `List<String> typePatternList` — the portal chooser's type filter: globs
  (`*.png`, matched case-insensitively on the whole name) or MIME types
  (`image/*`, `image/png`, approximated from the extension; an unknown MIME
  type filters nothing). Empty lists every file; folders always pass.
- `bool isDirectoryOnly` — list folders only (the portal's folder picker).

The hidden-files flag is a [view option](#view-options), not pane state.

`FileEntry` is the immutable row model:

- `String name`, `DirectoryPath path`;
- `bool isDirectory`;
- `int size` (files only; sentinel for directories);
- `DateTime? modified`.

`DirectoryPath` is the shell's path value type (normalised absolute path) so
providers can be keyed by it and equality works.

## Icons

A small `extension → glyph` map for the common cases (image, video, audio,
text, pdf, archive, code, executable); anything unknown gets a generic file
glyph. No MIME database, no themed-icon lookup.

## Not yet built

From the application's design (#383), still to come:

- *Open a terminal here*, once the Terminal application exists;
- drops from a Wayland client into Files;
- the picker rebuilt on the application's columns (the chooser keeps the
  overview's explorer, with the places menu and drops from Files; its
  placement as a sheet over the whole tile is still to design).

## Overview Files pane

The overview's **Files** search mode shows the same listing as a single list,
driven by the overview's selection and keyboard contract.

### Placement

- New module `src/shell/lib/file_explorer/` with `model/`, `provider/` and
  `widget/` subdirectories.
- `SearchEngine`'s `SearchMode.file` branch renders `FileExplorerView` instead
  of `FileSearchResult`; the placeholder widget is deleted.
- The pane reuses the overview's `SearchInput`. In file mode the typed text is
  a **live filter of the current directory** (case-insensitive name match over
  every entry, directories included), not a global file search.

### Layout

A single scrollable list inside the same card as the other search modes.

- A header row with an **up** button, the **breadcrumb** and the **view
  options** button (top right).
  - The breadcrumb sits on a rounded track: the path segments as clickable
    labels separated by chevrons, the current segment emphasised, scrolling
    horizontally from the current directory. A path inside `$HOME` starts at a
    **Home** crumb instead of spelling out `/home/<user>`; any other path starts
    at a `/` crumb.
  - The view options menu edits the [preferences](#view-options) in place; the
    menu stays open while toggling so several options can be changed at once.
- The **listing**: one full-width row per entry. Each row shows a type glyph
  in the type's accent colour (folders use the theme's primary colour), the
  name, and — when details are on — a second line
  with the size of a file or the item count of a folder (`Empty`, `1 item`,
  `12 items`; dotfiles counted only when hidden files are shown, and counted
  lazily for the rows on screen), then the modification date (time for today, day
  and month this year, full date otherwise). Folders end with a chevron.
  Hidden entries are drawn faded.
- The **selected** row is a full-width `primaryContainer` fill; selecting an entry
  opens it in the overview's preview tab (see
  [`design/file_preview.md`](../design/file_preview.md)).

There is no locations column, no grid and no properties pane.

### State and providers

- `fileExplorerStateProvider` — the pane's state (Notifier), keyed by
  `ScreenId` because the overview is per screen.
- `directoryListingProvider(DirectoryPath)` — async family that enumerates one
  directory; `autoDispose`, cancelled on navigation.
- `fileExplorerSettingsProvider` — the persisted [view options](#view-options).
- `filteredEntryListProvider` — derived list applying `filterText`, the type
  filter and the view options.
- **Selection** is not held by the pane: it lives on the screen's `Overview` as
  `selectedIndex`, an index into the active mode's result list. The pane is
  presentational — it receives `selectedIndex` and click/keyboard callbacks —
  and `OverviewContent` maps the index back to the file path for the preview.
  A change to the filter focuses the first entry (opening its preview); a
  change of the search mode clears the selection.

### Navigation and selection

- A single click **selects** any entry; a double click **opens** it — a
  directory is entered, a file goes to its handler.
- `Super+W`/`Super+S` move the selection over the current filtered, sorted list
  and scroll it into view, clamping at the first and last entry (no wrap);
  `Super+D` activates the selected entry (see the overview's
  [keyboard contract](overview.md#keyboard)).
- `Super+A` goes up to the parent directory, the same action as the breadcrumb
  and the up button (a no-op at `/`).
- The breadcrumb is laid out from the left, right after the up button, and
  scrolls so the current directory stays visible when the path is too long to
  fit.
- Going up, or jumping to an ancestor from the breadcrumb, **pre-selects the
  directory you came from** once the parent listing loads.
- Entering a directory (double click, `Super+D`/`Enter`) **selects its first
  entry** once the new listing loads, so the preview and the keyboard are ready
  to move on immediately (an empty directory selects nothing).
- Activating an entry with `Super+D`/`Enter` also clears the filter, so the new
  directory is shown unfiltered. With nothing selected, the first entry is the
  one activated.
- The initial directory is `$HOME`.
- Symlinked directories are listed as directories and followed.
- A path that is missing, not a directory or unreadable puts the pane in an
  **error state** with the failing path and a retry, never a crash.

### Opening entries

- Opening is triggered by a **double click**, `Enter`, or `Super+D` on the
  selected row; a single click only selects and previews.
- A file entry is opened with the user's **default handler** by shelling out to
  `xdg-open <path>`, falling back to `gio open <path>` when `xdg-open` is not
  installed. Both resolve the handler through the desktop MIME database, so the
  choice matches the rest of the session. The handler runs as an application,
  in a scope of its own (`app-veshell-opened-<id>.scope`), not as a part of the
  compositor: see [Memory](browser.md#memory).
- A directory entry is opened by entering it.
- Once a launcher starts, the overview is dismissed so the launched window is
  visible, the same way navigating to an application tile dismisses it.
- The launched application is **not** attributed to a tile: it surfaces as an
  ordinary new window and the matching engine handles it like any other launch.
- No `open with` chooser.

> Launching the handler **as an ephemeral window** instead of a workspace tile
> is explored in
> [`design/file_explorer_ephemeral_launch.md`](../design/file_explorer_ephemeral_launch.md).

### Milestones

1. **M1 — list and navigate.** Module skeleton; `DirectoryPath` and
   `FileEntry`; `directoryListingProvider`; `FileExplorerState`; list rows with
   icons; breadcrumb + up; filter; error state. `FileSearchResult` is removed
   and `SearchEngine` renders the explorer. *(landed)*
2. **M2 — open.** Default-handler launch via `xdg-open`/`gio open`. *(landed)*
3. **M3 — selection, keyboard and preview.** Single click selects and previews,
   double click or `Super+D` activates, `Super+W`/`Super+S` move the selection
   (clamped), `Super+A` goes to the parent directory, `Super+Tab` switches the
   search mode; the `OverviewContent` slot renders the preview
   ([`design/file_preview.md`](../design/file_preview.md)) for the phase-1 types
   (text, raster image, SVG, binary hex, metadata fallback). *(landed)* The
   external backends followed: PDF and office pages, video posters, audio
   tags and covers, archive listings and font samples. *(landed)*

4. **M4 — view options and readability.** The persisted view options menu
   (hidden files, sort key and direction, folders first, details), coloured
   type glyphs, two-line rows and the Home breadcrumb. *(landed)*

> **Status:** M1–M4 landed, and the selection/keyboard layer now covers the
> application, file and settings modes.

Each milestone must pass `cargo check` (Rust + full Dart build),
`../.flutter_sdk/bin/flutter test` for new tests, and `cargo fmt`.

## Portal file chooser

The trusted FileChooser dialog (`file_chooser/`) embeds the same explorer with
its own browse state. A Web page's file input opens it too
(`FileChooserRequest.ask`), without the portal: the decision goes to the page.

- **It takes the keyboard on open.** The hosting tile keeps its own focus node
  focused, so the dialog requests focus explicitly rather than relying on
  `autofocus`: a save dialog focuses the file name with the base name selected
  (`report` in `report.pdf`), ready to be retyped; the other modes focus the
  search field. A click inside the chooser keeps the keyboard there, and the
  tile's window gets it back when the chooser closes.
- The search field filters the current folder live; `↑`/`↓` move the selection
  and `Enter` opens the selected (or first) entry. Entering a folder clears the
  search. In a save dialog, picking a file copies its name to the name field
  and `Enter` in that field saves.
- The application's filters are offered in a type menu next to the search,
  the **first filter applied by default**, then *All files*. They filter the
  listing through `typePatternList`, independently of the search text.
- The folder picker lists folders only and returns the selected folder, or the
  current one when none is selected.
- The selection is tracked by path, so filtering or re-sorting never moves it
  onto another entry.
- The places menu of the Files application (`FilesPlacesMenu`) sits before
  the search: home, user folders, bookmarks, volumes and trash.
- Entries dragged from a Files tile drop onto the listing: their folder opens
  with the first one selected, or all of them marked when the request allows
  `multiple`, ready to accept.
