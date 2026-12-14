# ApplicationLauncherTileable

## Description

The ApplicationLauncherTileable is the [Tileable](tileable.md) that ends every
workspace's tile row. It holds no application: it starts new ones, each in an
[ApplicationTile](application_tile.md) that stays in the layout even when the
application is closed.

## Layout

- The search field sits above the application grid and grows to at most
  720 px. While it holds text, a clear button empties it.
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

## Properties

