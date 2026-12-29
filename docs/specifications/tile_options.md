# Tile options

Status: designed, not built yet. The [steps](#steps) say in what order; what
is described elsewhere is what the shell does today.

## Description

Three options say how an [ApplicationTile](application_tile.md) behaves:

- **Display mode**: maximized, fullscreen, game or floating;
- **Persistent**: whether the tile stays in the layout once its application
  is closed;
- **Private**: what is saved of the tile, and whether captures show it.

## Whose options they are

- A tile owns its options. They are saved with it.
- Each workspace keeps the options of its
  [launcher](application_launcher.md), saved with the workspace. They are
  *launch* options, not a setting its tiles share: a tile gets a copy as it is
  launched, and changing them later changes no existing tile. Launching does
  not reset them. A new workspace starts with maximized, persistent, not
  private.
- A tile moved to another workspace keeps its own options, and takes none from
  the launcher there.

The selected tile's tab changes its options at any time: the menu of its
display mode (`DisplayModeMenuButton`) also holds *Persistent* and *Private*.

Native applications are always maximized: the launcher's display mode does not
apply to them, and their tab's menu lists no mode. They follow the other two
options.

## Persistent

A tile that is not persistent leaves the layout when its application closes
(its window, or the native application itself), and is not restored when the
shell starts. Its tab's title is in italics, with a pin that makes the tile
persistent.

- A window hand-off (an application closing one window to open the next, as a
  splash does) does not remove the tile while its launch still runs, as for an
  [EphemeralWindow](ephemeral_window.md).
- A launch that fails keeps its tile until its logs are dismissed: they are
  what explains the failure.
- The tile's preview, if any, is removed with it.

## Private

Private and persistent are independent: a private tile may stay in the layout.
It then keeps its place, but nothing of what was done in it.

| | Tile | Private tile |
|---|---|---|
| Application, place, options, custom exec | saved | saved |
| Title | saved | never written |
| Last frame (`window_previews`) | saved | never written |
| Resume context: document, directory, command | saved | never written; it starts afresh |
| Most used, visited pages | counted, kept | neither |
| Notifications | in the history | leave with their popup |
| Files, Terminal | their exact state | the folder they were launched on |
| Web | address, title, icon, back and forward | the bookmark it was launched on, if any |

An address or a search typed in the launcher is not kept by a private tile:
the words themselves say what the page was.

The application itself runs as usual, with the user's accounts and settings.
What it writes on its own (its recent files, its history) is out of the
shell's reach. Only Web has a session of its own for it (see
[Private pages](browser.md#private-pages)).

### Changing it on an open tile

- On: what was already saved is erased (title, preview, resume context, the
  notifications in the history).
- Off: saving starts from there; nothing from before is recovered.
- A Web page cannot change session: it is loaded again in the other one, so
  what was typed in it is lost. A `TileQuestion` asks first.

### Captures

The user sees a private tile as any other. No capture does, the user's own
screenshots and recordings included: to capture the tile, turn *Private* off.

- **Sharing a window**: its windows are not offered as sources. One already
  shared when the tile becomes private ends its share.
- **A screen, or a region of it**: in the tile's place, a plain surface with
  the private mark; in the tab's, the mark and *Private*, without the
  application's name or icon.
- The mask follows all that shows the tile: its popups and dialogs, a floating
  window out of its tile's bounds, fullscreen and game modes, its frosted or
  morphing copies (the overview's backdrop, the opening and closing
  animations, a tile being grabbed), its notifications and its media card.
- A frame whose mask is not known yet is not captured without it: the mask
  errs on the side of hiding.

The compositor composes captures from the shell's own frame, where a client's
window is already drawn (`src/embedder/capture/mod.rs`): the shell has to
report the rects to mask with the frame they belong to, or a moving tile would
show at its edges.

## Steps

1. The options, per tile and per workspace, with tiles that are not
   persistent.
2. The launcher (see
   [its own design](application_launcher.md#still-to-build)).
3. Private, what is saved.
4. Private, captures.

*Private* is offered for applications once both its steps are done: before
that, it would promise more than it does.
