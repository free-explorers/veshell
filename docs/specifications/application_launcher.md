# ApplicationLauncherTileable

## Description

The ApplicationLauncherTileable is the [Tileable](tileable.md) that ends every
workspace's tile row. It holds nothing itself: it opens an application, a page
or a folder, each in an [ApplicationTile](application_tile.md) that stays in
the layout even when the application is closed, unless launched otherwise.

## Layout

- The search field sits above the grid and grows to at most 720 px. While it
  holds text, a clear button empties it. Its [results](#search) open below it.
- Beside it, at the right edge of the grid (below it when the launcher is
  narrower than 800 px), the launch options: the display mode, the one in use
  showing its name (which opens as the previous one's folds), and *Persistent* and *Private*, two switches
  with their icon, which their tooltip names and explains (`LabeledSwitch`). They
  are the workspace's, remembered from one launch to the next, and copied to each
  tile launched (see [Tile options](tile_options.md)). A click on one leaves the
  keyboard in the search field, and the results open.
- The most used items sit in a card of their own: one row, as many as fit,
  above the card of the grid.
- **The grid** lists the applications, the pages bookmarked in Web
  (`browser.bookmarks`) and the folders bookmarked in Files
  (`gtk-3.0/bookmarks`), all the same size, in one alphabetical order
  (`launcherItemsProvider`). The bookmark of a folder that does not exist is
  left out. **Web** is not listed: the search and the bookmarks open its pages.
  It stays a native application, named *Web* in the settings, the overview and
  by its tiles.
- **The filter**, at the head of the grid: *All*, *Applications*, *Sites*,
  *Folders*. It applies to the grid alone, not to the most used nor to the
  search, and is remembered with the workspace (`Workspace.launcherFilter`).
- **Bookmarks**: the grid ends with *Add* (absent when only applications
  show), which takes an address (the [address
  entry](browser.md#address-entry)'s rules) or an existing folder (a path
  starting with `/` or `~`), and an optional title. A bookmark's menu (right
  click or long press) renames and removes it; it has the keyboard while open.
  Its tooltip is its address.
- The whole launcher tile scrolls, not the list card: browsing scrolls the
  search field and the most used away and gives the list the tile's height.
  The list card always reaches the bottom of the tile, however little it
  lists. The search field keeps the keyboard while out of
  view; typing, clearing or launching scrolls back to the top, and the
  keyboard selection is scrolled into view as it moves.
- "Most used" is a frecency: launches from this launcher or the overview
  search each add one to an item's weight, which halves every week, so
  a habit that stops fades out within weeks. The weights are remembered across
  sessions. A bookmarked page weighs its launches or its
  [visits](#visited-pages), whichever weigh more: a launch is a visit too.

## Search

The results open below the field, over the grid, which does not change. They
are one list, without categories: an icon, a name and a second line (*Application*,
an address, a folder) that says what each is, with what the search matched in
bold.

- Applications, bookmarks, folders and [visited pages](#visited-pages)
  together (`searchLauncherItems`): those whose name or address starts with the
  search first, then those with words that start with every word of the search,
  then the applications whose `Keywords` do. The most used come first within
  each. Seven at most.
- Then, always last, *Search in Web*, with the search engine to choose
  (`browser.searchEngine`).
- An address (the [address entry](browser.md#address-entry)'s rules) comes
  first, as *Open*.
- `Escape` or a click outside closes the results and keeps the text; typing,
  an arrow, `Enter` or a click in the field opens them again.
- An empty field shows nothing below it, focused or clicked.
- Nothing typed leaves the shell before it is opened: no suggestion is asked
  from the search engine.

### Visited pages

Web keeps the pages visited, as a browser's history
(`BrowserVisitedPagesState`, persisted as `browser_visited_pages`): address,
title, icons, weight of its visits and last one.

- A visit counts once a page has loaded, once per address, wherever it was
  opened from. Only `http` and `https` pages are kept, without the user name
  and password an address may carry, and none of more than 2048 characters.
  Private pages are never kept. With *Private* on, the search shows none.
- The search matches their titles and addresses (without the scheme and
  `www.`), and ranks them by frecency, as the rest. A page that is also
  bookmarked shows once, as the bookmark.
- × on a visited page's result forgets it. Settings › Browser clears them all.
- Pages not visited for 90 days are forgotten, and at most 2000 are kept, the
  least used leaving first.

## Opening

Launching an item creates its tile at once, in the launcher's place,
and selects it. The launcher moves aside to the next slot, under the new tile
(even when a single tile is shown, where it slides out of view), and is never
shown twice: it holds still while the launched item lifts out of it as a card,
then slides away, arriving as the card lands.
The tile opens with the launched item morphing into its
[placeholder](application_tile.md), from where the item was:

- the item, as a card of the launcher's card color, grows into the
  placeholder's centered card (its rect, corners and translucent color);
- the item's icon and label travel to the placeholder's icon and title, the
  label growing into the title;
- the rest of the card's content fades in at its place;
- behind it, the placeholder's blurred icon backdrop fades in early, in the
  first quarter of the morph, hiding the launcher as it slides away;
- the item detaches from the launcher: its button there is hidden, and a new
  one fades in at its place as the card lands. Only the section it was
  launched from (the most used row or the list) replaces it; its copy in the
  other section stays.

The tile's placeholder is mounted from the start (it holds the keyboard) but
only painted once the morph, which ends exactly as it looks, is over. With
animations disabled, the tile opens without it.

The application starts at once, as a [native one](native_application.md)
opens: there is no Start to press. The launcher marks the tile as starting
(`StartingTiles`) as it creates it, and its placeholder begins the launch on
its first frame. A starting tile shows its launch as an ephemeral window does:
what the application prints, in a card filling the tile (a progress indicator
until the process is there), then its window shown whole beneath the logs,
which fade out over it, with no card opening (a window that comes while the morph
plays shows at once as it ends: the morph has drawn it). Nothing flies onto it either: the item's card grows into the whole
tile (so does a native application's, open at once: Files, Terminal), the item's icon and label fading out early where they were (accelerating, as
exits do), and the
tile fades in inside it as it is (`TileFace`): the logs, or the window if it
has come already. The card fills the tile in the first 55% of the morph,
easing in and out (the emphasized curve the flying card moves on) to settle on
the tile's edges; the launcher holds still until it has and slides aside in the rest, out of sight under the filled card, done
as the tile takes over. The morph draws the tile rather than letting it show
through: the launcher sliding aside paints over the tile meanwhile. The tile
stays starting until its window has shown or the user dismisses a failed launch
(closing the logs, Forget); a launch that fails keeps its logs, with Retry and
Forget, and one that times out falls back to the card. A later Start or Resume
from the tile's card keeps the card, as before. The overview's search already
starts what it opens, in an ephemeral window.

## Keyboard

The launcher's search box autofocuses while the launcher is shown, and keeps the
keyboard while the launcher is used:

- With an empty search, one item of the grid is selected: the first one, until
  the selection is moved. `Up`/`Down` move it by a row, crossing between the
  most-used card and the grid, and `Left`/`Right` by one item, up to *Add*. It
  is outlined only once an arrow was pressed. `Enter` opens it.
- With a search typed, the keyboard is the results': `Up`/`Down` move the
  selection, the first result at first, and `Enter` opens it. `Left`/`Right`
  stay the text's.
- `Ctrl+Enter` always searches in Web. With no other result, that entry is the
  first one, so `Enter` does too.

Launching, by keyboard or click, clears the search.

## Properties

