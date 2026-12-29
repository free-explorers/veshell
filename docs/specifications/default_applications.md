# Default applications

## Description

What another application opens, a link or a folder, goes to the application
the user chose for it: Veshell's own [Web](browser.md) and
[Files](file_explorer.md) unless they chose another. The shell's own open over
the window the user acted in, and can be taken out to a tile.

## Choosing

Settings' *Default Applications* has one entry per `DefaultApplication`:

| Setting | Opens | Default |
|---|---|---|
| `defaultApplications.webBrowser` | `http` and `https` links, HTML pages | `veshell.browser` |
| `defaultApplications.fileManager` | folders | `veshell.files` |

Each stores a desktop-file id. It offers the shell's own application, then the
installed ones that declare the first of its MIME types.

The choices are written to `$XDG_CONFIG_HOME/veshell-mimeapps.list`, which
`xdg-open`, the portals and the toolkits read first under Veshell, and only
there: another desktop of the same user keeps its own defaults. Only these
types are rewritten; the rest of the file, and a link to a file kept
elsewhere, stay. The shell's applications are installed as desktop files
(`extra/assets/veshell.{browser,files}.desktop`) that declare no MIME type, so
that no other desktop ever picks them, and are hidden from the menus, as the
launchers list the applications themselves. Without these files (a build run
from its tree) the defaults of the system keep applying.

## Opening

```
application → xdg-open, portal, toolkit → veshell open veshell.browser URI…
            → veshell-open-<display>.sock → `open` on `veshell/open` → shell
```

- `veshell open APPLICATION [URI]…` is what the desktop files run. It hands
  the request to the compositor of its `WAYLAND_DISPLAY` over a socket of the
  runtime directory that only the user can reach, one JSON line per request,
  with the activation token it was started with; it opens nothing itself.
- `org.freedesktop.FileManager1` is served by the compositor for *Show in
  folder*: `ShowItems` shows the files selected in their folder, `ShowFolders`
  the folders. It goes to the user's file manager. It is owned where the
  notification server is: not by an instance nested in another session.
- A request that an application cannot open (`NativeApplication.stateForUri`
  gives no state: another scheme, a remote host) is logged and dropped.
  Another file manager than Files gets the folders.

## Over the window it came from

The **origin** is the tile of the window the activation token names, else the
one that has the keyboard. The application opens in its dialog area, as its
tile's tab with *Extract to new tile*, and its tile is brought into view. It opens
in a tile of its own next to the selected one instead when the origin is
closed, is a tile of the same application, or shows no dialog area (floating,
game mode), or when there is none (the overview).

A tile shown this way is a **hosted** tile (`HostedTiles`): a tile like any
other, with its state and its window, but without a place in a workspace.

- *Extract* gives it one right after its host and selects it. Nothing it holds
  starts again: the page does not reload.
- × closes it as any native tile, then removes it: it has no placeholder. The
  keyboard goes back to the host.
- It takes the keyboard while its tab is shown. What it opens (a page in a
  new tab, a terminal from Files) opens in the next tab; its dialogs and its
  file chooser show in its host's area.
- Its notifications are routed as its host's.
- Its host closing keeps it open over the placeholder; its host becoming
  floating or a game, or leaving, gives it a place next to it; its host removed
  with everything it shows takes it along.
- It does not outlive the session: one left by a shell that stopped is deleted
  at the next start.

## Limits

- Files are opened by their own MIME type: only links, pages and folders are
  chosen here.
