# Terminal

## Description

Terminal is the shell's terminal: a [native application](native_application.md)
whose windows are tiles. There is no internal multiplexer: a split is two
tiles, several terminals in one place are the tabs of a row.

Code: `src/embedder/terminal/` (pty, parser, grid, keys, saved content, shell
integration), `src/shell/lib/terminal_app/` (drawing, pointer, search, menus).

## Tile

- Listed as an application (`veshell.terminal`, *Terminal*). Picking it opens
  a tile in `$HOME`. Files opens one in a folder (*Open a terminal here*).
- The tile's state is `TerminalNativeState`: the directory the shell was last
  in. The placeholder's input and the closed tab name it (`~/src`).
- The open tab shows the title the application set (OSC 0/2), else the program
  running in the foreground, else the directory.

## Architecture

- **Compositor** (Rust): `alacritty_terminal` owns the pty (`openpty` + fork),
  reads it on a thread of its own, parses it into the grid and tracks the
  damaged lines. Large outputs never reach the Flutter UI thread: the
  compositor's event loop is woken once per batch and sends the changed lines
  at most once a frame (8 ms).
- **Shell** (Flutter): draws the lines it is sent, the way the GPU draws
  best, in a few batched calls whatever the screen holds:
  - each glyph (text, bold or italic, width) is rasterized once, at the
    screen's pixel ratio, into the glyph atlas: pages of a fixed size, filled
    one after the other, so that a new glyph redraws the page it goes to and
    never the full ones; the atlas starts over with the glyphs in use when
    its last page is full;
  - a frame rasterizes 256 new glyphs at most (about 5 ms): the terminal
    shares the shell's UI thread, and a screen of glyphs never seen (CJK
    text scrolling by) must not hold the shell's animations; the others
    follow in the next frames, blank until then;
  - a frame is the cell backgrounds and a block cursor as one draw of
    triangles, the straight box-drawing lines and block elements as another,
    every glyph as one draw of atlas sprites a page, tinted to their colors
    (emoji keep theirs), then the underlines, strikeouts and other cursor
    shapes as one more draw of triangles;
  - rectangles are not anti-aliased: a cell is a fraction of a pixel wide,
    and neighbors would each half-cover the pixel they share, a seam;
  - the powerline arrows, block elements and box-drawing lines (light, heavy,
    rounded) are drawn to the cell, not taken from the font, so that they
    meet their neighbors exactly: the straight ones as rectangles, the
    rounded corners and the arrows into the atlas once, anti-aliased; all of
    them placed from the cell's pixel-aligned corner, the same in every
    cell.
- **Protocol**: requests are `terminal_*` platform calls; the compositor's
  events (`title`, `cwd`, `foreground`, `bell`, `clipboard`, `exited`) come
  on the `veshell/terminal` channel. The screen updates, up to one a frame
  each, come as packed little-endian bytes, without a codec, on
  `veshell/terminal_screen` (the layout is `UpdateHeader`'s and
  `RowEncoder`'s in `terminal/render.rs`): the tile's id, the grid's size, the cursor and the
  view's state, then the changed lines as runs (column, text, foreground,
  background, flags), colors resolved against the palette the shell sends
  from its theme (`terminal_palette`); selection and search matches are
  resolved in the runs too. A run is text of one UTF-16 unit a column
  (ASCII, box drawing, accented letters: a box-drawing screen is a few runs
  a line), or a single character placed at its own column: wide, beyond
  the BMP, or with combining marks.
- **Font**: the families fontconfig sorts for the settings' family
  (`terminal.fontFamily`, `monospace` when empty; `fc-match --sort`): the
  first is the font, the others its fallbacks, which draw what it lacks (a
  prompt's icon font, symbols, emoji, other scripts). The size is
  `terminal.fontSize` (15 logical pixels by default, Alacritty's default,
  kept between 6 and 72); both settings apply to the open terminals at once,
  which resize to the new cells. A cell is the font's advance by its line height, each rounded up to
  whole device pixels, so that every column starts the same distance after
  the one before it. The text
  engine neither resolves generic aliases nor asks fontconfig for a missing
  character, so the terminal does: it reads each family's characters
  (`fc-list`) and lays a glyph out with the first family that has it, the
  whole list being slow to lay out with (a family per script).

## Keyboard

Keys reach the shell first, as everywhere: its hotkeys win (the same rules as
a focused client, `SurfaceFocus`). A key it leaves unhandled while a terminal
has the focus (`terminal_focus`: the compositor's key sink, as a shell text
field is) is encoded by the compositor, next to the
parser, from the xkb keysym and modifiers, in the terminal's modes (xterm
sequences, application cursor and keypad, Ctrl chords from the layout's Latin
level, Alt as an `ESC` prefix, compose sequences). Key repeats are the
shell's.

The terminal's own shortcuts: `Ctrl+Shift+C`/`V` copy and paste,
`Shift+Insert` pastes, `Ctrl+Shift+F` finds, `Ctrl+Shift+A` selects all,
`Shift+PageUp`/`PageDown` scroll by pages. Typing brings the view back to the
bottom. Focus changes are reported to applications that ask (`CSI I`/`O`).

## Pointer

- **Selection**: press and drag selects by character, a double click by word,
  a triple click by line; `Shift`+click extends it. Once made, it is the
  [primary selection](clipboard.md#primary-selection).
- **Middle click**: pastes the primary selection, whichever application owns
  it.
- **Wheel**: scrolls the scrollback; in an application holding the alternate
  screen it sends arrows (alternate scroll), or wheel reports when the
  application asked for the mouse.
- **Mouse reporting**: when the application asked for the mouse (vim, htop),
  presses, releases, drags and moves are reported (SGR, UTF-8 or legacy);
  `Shift` keeps them for the shell's selection, paste and menu.
- **Links**: URLs (`http`, `https`, `ftp`, `file`, `mailto`) are underlined
  under the pointer; `Ctrl`+click opens one with the default handler, its
  window over the terminal's tile (Web's page, when Web is the default).
- **Context menu** (right click): *Open link* and *Copy link* over a link,
  *Copy*, *Paste*, *Select all*, *Find*. A press anywhere else, in the
  terminal or not, closes it and does nothing more; a right click elsewhere
  moves it there.

## Search

`Ctrl+Shift+F` (or the menu) opens a field over the tile's top end. Text is
searched literally, case ignored unless it has a capital. `Enter` or the up
arrow finds the previous match (towards the top), `Shift+Enter` or the down
arrow the next; a match is selected and scrolled into view. `Esc` closes.

## Clipboard

Copy and paste go through the shell's clipboard, the compositor's data device:
they work with Wayland clients and the other native applications. Pasting is
bracketed when the application asked. An application may store text in the
clipboard (OSC 52); it is never let read it.

Entries dragged from Files drop into a terminal as their paths, quoted for
the shell and followed by a space, as a paste.

## Closing and reopening

A closed tile is closed: its shell and processes end (the shell is hung up,
then its systemd scope is stopped). Reopening it restores, without the
processes:

- **Content**: the main screen and scrollback (5 000 lines at most) as they
  were, colors included, then a dim *Session restored — date* line and the new
  shell's prompt. The alternate screen (an editor open at close) is not
  restored: the content saved before it took the screen stands.
- **History**: the tile's own command history, while every command still
  reaches the shell's global history.
- **Working directory**: the new shell starts where the last one was.

Closing a tile whose shell runs a program in the foreground (a build, ssh, an
editor) asks first, naming it, as a client with unsaved changes does. Without
one, the tile closes at once. A shell that exits on its own closes its tile
the same way.

A compositor crash or restart behaves like a close: the content is saved every
10 seconds while it changes, at each close and when the compositor exits.

### Saved state

One directory per tile, `terminal/<uuid>/` in Veshell's
[data directory](state_manager.md#what-the-tiles-keep) (mode `0700`): `screen` (the content, written back as a VT stream of text and SGR
sequences, which replays whatever the parser, and reflows at another width)
and `history`, both `0600`: scrollback and commands often hold secrets. It is
removed with the tile; the compositor also removes, at startup, the
directories of tiles that no longer exist.

### Shell integration

The shell is the user's (`$SHELL`, else the passwd entry). It runs in a
systemd scope of its own (`app-veshell-terminal-<id>.scope` in `app.slice`),
out of the compositor's cgroup and with the applications' OOM score, not the
compositor's lower one, with the environment of launched applications
and `TERM=xterm-256color`, `COLORTERM=truecolor`, `TERM_PROGRAM=veshell`,
`VESHELL_TERMINAL_SESSION=<tile uuid>`.

When the kernel ends a command for lack of memory, the shell goes on
(`OOMPolicy=continue`). Before systemd 253, whose scopes have no such policy,
the whole terminal closes, as when its shell exits.

bash, zsh and fish get a small script (installed in
`terminal/integration/` in Veshell's data directory), which reads the user's own
configuration first, then:

- loads the tile's history after the global one: the up arrow walks the
  tile's commands first, `Ctrl+R` still finds every command;
- appends each command to the tile's history and to the global one (bash:
  at the next prompt, without a fork; zsh: `zshaddhistory`);
- reports the working directory at each prompt (OSC 7), which the compositor
  reads off the pty, more reliable than `/proc/<pid>/cwd` at close.

| Shell | Loaded through | Tile history |
| --- | --- | --- |
| bash | `--rcfile` (reads `~/.bashrc`) | `<tile>/history` |
| zsh | `ZDOTDIR`, given back at once | `<tile>/history` |
| fish | `XDG_DATA_DIRS` (`vendor_conf.d`), given back at once | the `fish_history` session `veshell_<uuid>` |

With fish, the up arrow and `Ctrl+R` search the tile's session only; each
command still reaches the global history. Another shell runs as is: no tile
history, and its directory is only known if it reports OSC 7 itself.

In a [private tile](tile_options.md#private), nothing of the terminal is saved
and no command is kept, in the tile's history or the global one: `<tile>/`
does not exist, and the scripts keep commands only while its `history` file
does. A tile that becomes private while its shell runs loses the file, which
stops it at the next prompt. bash has then written the earlier commands to the
global history; zsh, which writes it as it ends, writes none. Another shell
gets `HISTFILE=/dev/null` when it starts private.

## Limits

- Processes do not survive a compositor crash or restart. Ptys owned by a
  separate user service would let a tile reattach to its session; restore
  being based on the saved grid, it can be added without reshaping this.
- No blinking cursor, no ligatures, no images (sixel, kitty graphics), no
  kitty keyboard protocol.
- A drop of files from a client into a terminal is still to build (see
  [NativeApplication](native_application.md#limits)).
