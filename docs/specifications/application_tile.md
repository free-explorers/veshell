# ApplicationTile

## Description

An ApplicationTile is a [Tileable](tileable.md) that holds an application and
stays in the layout even when the application is closed: a Wayland client,
resumed from its resume context, or an application the shell draws itself. A
tile whose *Persistent* option is off leaves with its application instead (see
[Tile options](tile_options.md)).

## Source

What the tile holds is its `source`, a sealed `TileSource`:

- `ClientSource`: a Wayland client, started from its desktop entry or custom
  exec and resumed from its resume context. It has the display modes, and the
  runtime state of its launch (`pid`, `isWaitingForSurface`,
  `resumeTimedOut`).
- `NativeSource`: an application the shell draws itself, kept on its exact
  state instead of a resume context: see
  [NativeApplication](native_application.md).

The rest is the same for both: the tab, the placeholder, the window the tile
displays (`metaWindowId`, a native application's own window included), its
dialogs, its preview and its place in the workspace. The tile's state
(`ApplicationTileState`) dispatches on the source where the two differ:
launching, closing, removing, the title, and the menu entries.

## Launch lifecycle

A launch runs the application through `AppLaunch` in a tracked
`veshell-launch-<tile-uuid>-*.service` unit. Removing the tile while the launch
has not produced a native window cancels that unit (`systemctl --user stop`,
i.e. SIGTERM to the cgroup); once a window is displayed the tile is no longer
pending and the application exits by closing its window. A launch whose process
is already showing a window under another tile is left running.

While the session is leaving (logout, reboot, shutdown), window-loss and
title-change events are transient: the tile does not persist them, so the last
complete window state survives into the next session. See
[state_manager.md](state_manager.md).

## Opening and closing

A tile's own launch opens its first window through the placeholder's centered
card: the window, already at its final place and size, shows through the card,
then the opening expands to the tile's edges as its corners straighten. A tile
the tiled launcher started is the exception: it shows its launch full tile,
which fades out over its window (see below).

Closing plays it backwards: the placeholder is shown whole at once, and the
window wraps back into its card over it (the opening narrows to the card, its
corners round, then the window fades out into the card's content). A closed
window has no surface left to paint, so when the shell asks it to close (the
tab's close button, the close shortcut, the menu, a middle click) the tile's
frame is captured at that moment and is what wraps up: what the shell painted,
and the window's own frame, which the compositor copies into a texture of its
own as the request arrives, before the client handles it. Nothing the client
paints afterwards (its teardown, a recycled buffer) reaches the copy, and a
window that stays (a client asking first about unsaved changes) keeps painting
normally. The shell releases the copy once the closing is over, the compositor
after 5 seconds at most; a captured frame is dropped after 5 seconds if the
window stays. A window that closes on its own (the application quitting,
crashing or being killed) wraps up the same way from the last frame it
committed, which a client that is gone can no longer change: the compositor
keeps that texture for the closing, and the shell remembers where it was
painted, so it shows over a plain surface in place of the frame the shell did
not capture. A window shown again (a splash handing over, a recreated surface)
cancels the closing. Floating tiles, and the shell with animations disabled,
do neither.

The tile's last frame is also persisted, as `window_previews/<uuid>.png` in the
compositor's [cache directory](state_manager.md#what-the-tiles-keep): from the frame captured when the shell asks the
window to close, or else from the window's last committed frame when it is
removed. Nothing is copied while the window lives. The compositor stores the
window's content (without client-side decorations) averaged down to one pixel
per frost sigma (`frostSigmaFor`) and blurred by one more pixel, so the file
never holds a readable window: what was averaged together cannot be recovered,
and scaled back up it matches the shell's frost. A frame with nothing to show
(fully transparent, or one plain colour, as a client clearing its window as it
quits) is not stored, and the previous preview stays. The file is readable by
the user only. A sidecar, `<uuid>.layout`, written by the shell once the window
is gone, records the window's content size and whether it filled its tile. The
placeholder paints the stored frame at that size under the same glass as the
dialog backdrop and the overview (vibrancy, wash and grain), instead of the
application icon, until the tile displays a window again; the closing
animation ramps the live frame to that same frost. The files are removed with
the tile, once the compositor stopped writing for it, and the compositor
removes at startup the previews of tiles whose state is gone.

## Placeholder card

Every closed tile's card holds the same parts, whatever the application
(`PlaceholderCardContent`):

- **top right, contextual actions** on the tile: an application's display
  mode and its menu (record a launch, forget the saved context); a Browser
  page's *Private* switch; none for Files and Terminal;
- **in the middle, its icon and title**, the icon beside the title when the
  card is wide, above it when it is tall (an application's artwork replaces
  its icon), and **below the title, its input**: what the tile opens on, to
  change (`PlaceholderInput`). An application's command (the custom exec,
  ↺ back to the entry's), the folder Files shows or Terminal starts in, a
  Browser page's address (× forgets the page). A click makes the input a
  field, outlined in the primary color while it has the keyboard (as is the
  Browser's search box): Enter (or ✓) takes what was typed, Escape gives the text back; a
  folder that is not there is refused, the field staying open in the error
  color;
- **at the bottom, the call to action**: what a click on the card or Enter
  does, the same for every tile, new or with a saved context: *Click to
  start*; or Retry and Forget after a resume that failed. What the tile
  starts on is the input's to say.

The actions row keeps its height without actions, so the middle sits at the
same place for every application.

The menu of the tile's tab (right click or long press) offers its display mode
too, *Persistent* and *Private*. A tile the tiled launcher opened starts at once, without
showing its card, on the options chosen there. A native tile, always maximized,
has no mode to choose.

## Resume context

A tile that has no window resumes its saved work when clicked; it is never
started "fresh". Fresh launches remain the launcher's job (overview/app
drawer), and nothing is started automatically at shell startup.

The context lives in `ApplicationTile.resumeContext`, separate from
`properties` (which follows the currently displayed window and is overwritten
by helper surfaces). It stores:

- the saved working directory;
- the captured argv (fallback command line);
- whether this tile started the process the argv was captured from;
- the executable identity;
- the tracked-launch cgroup, used to find sibling tiles;
- terminal shell/working directory and the foreground program to replay;
- the capture time.

### Capture

The context is captured from the launch configuration, refreshed from
`process_info` when a window maps and when its title changes, and polled every
2 seconds while the tile displays a window. Close requests take a fresh snapshot
first, so a foreground program that exited since the last poll (the user quit
`htop` and closed the tile immediately) is not saved and replayed. Rust reads
`/proc/<pid>/cmdline`, `cwd`, `exe`, and — for terminal windows — the shell
descendant and its foreground job. Capture never blocks a launch; unreadable
`/proc` facts simply leave the previous context in place.

Windows started outside the shell are captured the same way: the displayed
process is the source of truth, not the fact that this shell launched it.

A command line belongs to one tile: the first one that receives a window of the
process, which is the one that started it (a launch's windows are gathered by
its tile before they are redistributed). A single-instance application (Firefox,
VS Code) shows the windows of every later launch from its first process, whose
arguments say nothing about the other tiles: those keep the command they were
saved with when it ran the same program, else store this one as not their own
(`ownsCommand`). The launch
cgroup is not used for this: a program started from a terminal tile shares that
tile's. Once the owning tile is gone, its command goes to the tile its window
moved to (an ephemeral window made persistent), and to no other.

### Relaunch

1. A custom exec is the tile's own `Exec` line and resumes exactly like the
   entry's (step 2): the editor starts from the entry's `Exec`, so its field
   codes and arguments mean the same thing. It is not a shell command; shell
   syntax needs an explicit `sh -c '...'`, as in a desktop entry. The editor
   keeps an edit when the user clicks elsewhere (on Resume), not only on
   Enter or ✓.
2. Otherwise the desktop entry's `Exec` is parsed into argv, `%i/%c` are
   expanded and `%f/%F/%u/%U` are filled with the local files the tile was
   opened with. Arguments and paths are never interpolated into a shell string;
   `systemd-run` receives them as discrete argv elements.
   Nothing else of the captured command is replayed: the line is how the
   application starts, and the application decides what it restores. Captured
   options are the line's own, or internal (Electron's, Steam's); a URL is what
   a browser was first asked to show, or a one-shot action (`discord://`, a
   login's callback). Options the user wants belong in the custom exec.
   A file is reopened when it still exists, the line has a document field code
   (a line without one, as a Firefox web application's, is complete), the
   captured command is the tile's own, and the file is neither one of the line's
   arguments, nor a directory after an option the line does not have
   (`-profile <directory>`; a plain file there is as likely a document after a
   flag), nor, when the captured process is not the line's
   program, a file of that program: a wrapper that exec'd another binary
   (Zotero's `zotero` script runs `zotero-bin -app
   /usr/lib/zotero/application.ini`), or a `flatpak run`/`snap run`/shell
   launcher that hides it, has its own installation files (next to the
   executable or under `/usr`, `/opt`, `/app`, ...) among its arguments.
3. If the desktop entry is gone, the captured argv/executable is used whole, by
   every tile of the process: nothing else identifies the application
   (`electron /usr/lib/app/app.asar`).
4. A saved cwd that is gone falls back to `$HOME` (then the compositor cwd);
   a tile with no captured context keeps the compositor cwd. A missing
   document is dropped, and an unusable command leaves the tile as a
   placeholder. The click is never refused because part of the context is
   stale.

### Sibling tiles

The clicked tile owns the launch gather. After the burst settles, the matching
engine distributes the extra windows to matching sibling tiles by title; the
application is launched only once. There is deliberately no separate sibling
arming: letting a sibling compete before the settle would skip the title
arbitration for windows that restore their title later.

### Failure, retry and forgetting

A resume that produces no window within ~25 seconds clears the waiting state,
keeps the context and shows Retry / Forget. Retry cancels a still-pending
launch before starting again, so it cannot spawn a duplicate. Forget clears the
tile's resume context and title but keeps the tile, its app id, display mode and
custom exec.

Closing a window does not clear the context. Only Forget or removing the tile
does.

A click on the placeholder (*Click to start*) starts the tile: a Start while
it has no saved context yet, a Resume afterwards. A tile opened from the tiled
launcher starts at once instead (see
[ApplicationLauncherTileable](application_launcher.md)).

While a Start or Resume waits for its window, the card shows what the
application prints, and keeps it after a failed launch, with Retry and Forget.
A tile the tiled launcher started shows it in a card filling the tile instead,
as an ephemeral window does. When its window comes, the window shows whole at
once beneath it (`WindowOpenTransition.crossFades`), without the card opening,
and the logs fade out over it quickly, accelerating as exits do
(`PlaceholderSwapTransition.fadesOut`), unchanged
until they are gone: the tile stops starting only once the fade ends. A failure
keeps the logs until dismissed, and a wait that times out falls back to the
card and its Retry.

When no desktop entry matches the tile's app id, the placeholder shows the
tile's last saved title and the saved command (captured argv, then executable)
instead of "Unknown". The saved command is the same fallback relaunch uses, so
the tile does not hide the command it will actually run.

## Terminal resume

For a terminal window the tile stores the shell and the shell's cwd, plus a
foreground program when it is safe to replay.

### What is captured

A foreground program is stored only when all of these hold:

- Rust reported it as the shell's actual foreground job (`tpgid`, not merely a
  child process);
- its basename is on the allowlist in
  `src/shell/lib/application/model/terminal_program_policy.dart`
  (editors, pagers, monitors, file managers, multiplexers and `man`/`info`);
- it is not a shell, not in the explicit denylist, and not a build tool,
  interpreter, package manager or remote-session command;
- its captured executable still exists and is executable.

Shells, `ssh`, `sudo`, package managers, builds, scripts and arbitrary commands
are never replayed. If the program cannot be represented safely, the tile keeps
the shell cwd only.

### Resume

The terminal starts in the shell cwd, then the saved program is run inside it:

```text
/bin/sh -c 'if [ -n "$1" ]; then printf "\033]0;%s\007" "$1"; fi; shift; "$@"; exec "$0"' <shell> <title> <program> <args...>
```

The wrapper is non-interactive and non-login. When the program exits, it execs
the captured shell, so the terminal stays at an interactive prompt. Program and
arguments are positional argv elements, never shell-interpolated text.

Before starting the program, the wrapper seeds the terminal title with the
tile's saved window title (control characters stripped, length bounded); when
that title is empty or only the terminal emulator's own name, the program's
basename is used instead. The title normally comes from the interactive shell's
prompt hook, which does not run while the program is alive; without seeding, a
resumed `htop` would keep the terminal emulator's own title (`Alacritty`) instead
of `htop`.

The wrapper is an implementation detail of the resume, not part of the captured
context: process inspection unwraps it and reports the shell it will exec and
the program it is running. That is what lets a second close and resume replay
the same program instead of falling back to a fresh shell.

Command separators come from a small terminal table:

- `alacritty`, `xterm`, `urxvt`, `st`, `sakura`, `konsole`,
  `xfce4-terminal`, `ghostty` → `-e` / `-x` variants;
- `foot`, `kitty`, `gnome-terminal`, `kgx` → `--`;
- `wezterm` → `start --`, with `--cwd` when a cwd flag is needed.

Known terminals also get their own working-directory flag where the emulator
uses a server and would otherwise ignore the inherited cwd. An unknown terminal
is not guessed: the tile opens its normal shell in the saved cwd and drops the
program with a log line. A missing program, a non-executable program or a
missing shell does the same.

`htop` is therefore resumed; `ssh`, `sudo`, `make` and arbitrary scripts are
not.

### Custom exec

A tile with a custom exec keeps it as the base command and still applies the
saved cwd. If the custom command is a recognised terminal without a command
separator, the saved foreground is appended with that terminal's syntax. If it
already supplies a command (`-e`, `--`, `--command`, ...), it is left alone. A
non-terminal custom command never gets a terminal program appended.

### Refresh

Shell cwd and foreground are refreshed while the terminal window lives (title
changes and the 2-second process-info poll). The last context is kept when the
window closes; closing the terminal does not forget it.

## Immersive fullscreen

A client that goes fullscreen inside a `maximized` tile covers its whole
monitor, panels included, for as long as its tile is selected and holds the
keyboard (no dialog selected over it): the window zooms out of the tile at once,
and zooms back into it, still fullscreen, as soon as the keyboard goes elsewhere
(the overview opens, another tile, workspace or monitor takes it). Giving the
tile the keyboard again zooms it back out. Moving the pointer and typing change
nothing: they go to the client.

Unlike [gaming mode](gaming_mode.md) this stays inside Flutter: the surface is
drawn by the shell, input keeps flowing through it, and nothing is grabbed.

- The zoom is a non-opaque route on the monitor's navigator. It never takes
  focus, so the tile's focus node keeps the keyboard and activation throughout.
  The tile stays mounted underneath: the route draws a second view of the
  surface, grown from the tile's bounds, which are followed throughout the zoom
  (the tile can slide into place, or away, meanwhile).
- The window's popups are shown over the monitor with it. Only one of the two
  views tells the compositor where the surface is: the route's once the zoom is
  over, the tile's as soon as the window starts back.
- The pointer over the window counts as over the tile's screen, so the Super
  hotkeys and the swipes act there. `Super` + drag does not grab a tile whose
  window covers the monitor.
- While out of its tile, the window is configured to the monitor's logical size
  and the tile stops sizing it; on the way back the tile re-asserts its own
  bounds. Until the client follows a configure, its committed buffer is scaled
  into the zoom, so the first frame sits exactly where the tile showed it.
- Leaving fullscreen, losing the keyboard or selection, a dialog being selected,
  a display-mode change or the window closing all zoom it back at once.
- `fullscreen`, `game` and `floating` tiles never do this.

## Properties

WindowState state; // placeholder or opened  
List<[Window]()> modalList;  
