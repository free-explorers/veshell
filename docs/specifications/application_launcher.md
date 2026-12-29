# ApplicationLauncherTileable

## Description

The ApplicationLauncherTileable is the [Tileable](tileable.md) that ends every
workspace's tile row. It holds no application: it starts new ones, each in an
[ApplicationTile](application_tile.md) that stays in the layout even when the
application is closed, unless launched otherwise.

## Layout

- The search field sits above the application grid and grows to at most
  720 px. While it holds text, a clear button empties it.
- Beside it (below it when the launcher is narrower than 800 px), the launch
  options: the display mode, the one in use showing its name, and
  *Persistent*, a switch (`LabeledSwitch`, as Web's *Private*). They are the workspace's, remembered from one launch to the
  next, and copied to each tile launched (see
  [Tile options](tile_options.md)). A click on one leaves the keyboard in the
  search field.
- With an empty search, the most used applications sit in a card of their own:
  one row, as many as fit, above the card of the alphabetical list. It is
  hidden while searching.
- The whole launcher tile scrolls, not the list card: browsing scrolls the
  search field and the most used away and gives the list the tile's height.
  The list card always reaches the bottom of the tile, so it keeps its height
  while a search narrows it. The search field keeps the keyboard while out of
  view; typing, clearing or launching scrolls back to the top, and the
  keyboard selection is scrolled into view as it moves.
- "Most used" is a frecency: launches from this launcher or the overview
  search each add one to an application's weight, which halves every week, so
  a habit that stops fades out within weeks. The weights are remembered across
  sessions.
- While searching, the part of each name the search matched is shown in bold.
  A search that matches nothing says so instead of leaving the grid empty.

## Opening

Launching an application creates its tile at once, in the launcher's place,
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

- Typing filters the applications, case-insensitively: names starting with the
  search come first, then names whose words start with every word of the
  search, then matches through the entries' `Keywords`. Within each of these,
  the most used applications come first.
- One application is selected: the first one, until the selection is moved.
  `Up`/`Down` move it by a row, crossing between the most-used card and the
  grid; `Left`/`Right` move it by one
  application once the caret is at that end of the search text (so the text
  stays editable). The selection is outlined only once the keyboard is in use
  (a search typed or an arrow pressed).
- `Enter` launches the selected application, so a search can be accepted
  without reaching for the mouse (an empty result list does nothing).

Launching an application, by keyboard or click, clears the search.

## Still to build

The launcher also becomes Web's [new page](browser.md#new-page): bookmarks and
folders sit beside the applications, and its search leads to Web.

- **Private**, with the other launch options (see
  [Tile options](tile_options.md#private)).
- **One grid**: applications, Web's bookmarks (`browser.bookmarks`) and the
  folders bookmarked in Files (`gtk-3.0/bookmarks`), all the same size, in one
  alphabetical order. The most used mix the three in the same way, and replace
  Web's top sites.
- **Filter**, at the head of the grid: *All*, *Applications*, *Sites*,
  *Folders*. It applies to the grid alone, not to the most used nor to the
  search, and is remembered with the workspace's options.
- **Bookmarks**: the grid ends with *Add*, which takes an address or a folder
  and an optional title (absent when only applications show). A bookmark's
  menu renames and removes it.
- **Web** is not listed: the search and the bookmarks open its pages. It stays
  a native application, named *Web* in the settings and by its tiles.
- **Search**: the results open below the field, over the grid, which does not
  change. They are one list, without categories: applications, bookmarks,
  folders and [visited pages](#visited-pages) together, those whose name or
  address starts with the search first, then those with a word that does, the
  most used first within each. Seven at most, then *Search in Web*, with the search engine to
  choose. A result's icon and second line (address, folder) say what it is.
  - `Up`/`Down` move the selection; `Enter` opens it, the first result at
    first.
  - `Ctrl+Enter` always searches in Web. With no other result, that entry is
    the first one, so `Enter` does too.
  - An address (the [address entry](browser.md#address-entry)'s rules) comes
    first, as *Open*.
  - `Escape` or a click outside closes the results and keeps the text.
  - An empty field shows nothing below it, focused or clicked.
  - Nothing typed leaves the shell before it is opened: no suggestion is asked
    from the search engine.

### Visited pages

Web keeps the pages visited, as a browser's history: address, title, icon,
number of visits and last one. Today it only keeps the most visited sites, by
origin ([Top sites](browser.md#top-sites)), which this replaces.

- A visit counts once a page has loaded, wherever it was opened from. Private
  pages are never kept.
- The launcher's search matches their titles and addresses (without the scheme
  and `www.`), and ranks them by frecency, as the applications. A page that is
  also bookmarked shows once, as the bookmark.
- × on a visited page's result forgets it. Settings › Browser clears them all.
- Pages not visited for 90 days are forgotten.
- With *Private* on, the search shows none.

## Properties

