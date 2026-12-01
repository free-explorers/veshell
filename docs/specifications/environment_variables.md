# Environment variables

## Description

Users define environment variables for their session in Settings → System →
Environment variables (Overview Settings, like the other groups). They are
stored under `environment.variables` in `settings.json` as a `NAME → value`
object and apply to every application Veshell launches.

The compositor builds the launch environment in the
`get_environment_variables` platform callback
(`src/embedder/flutter_engine/platform_channel_callbacks/get_environment_variables.rs`):
it starts from the built-in session variables, layers the user's variables on
top, and both returns the map to the shell and pushes it through the
`set_environment_variables` event. The shell forwards every entry to
`systemd-run --setenv=…` in `AppLaunch`, so tracked launches observe the user's
values regardless of the systemd user manager's own session environment.

The compositor also applies the variables to its **own process environment**
(`State::new` / `apply_veshell_settings`) so anything it spawns inherits them,
and imports them — together with the built-in session variables — into the
session's systemd user manager and the D-Bus activation environment
(`spawn_environment_import` in the DRM backend). That is what reaches portals,
xdg-autostart units and applications started outside the shell. The names are
passed to the import shell as positional arguments, not interpolated, so a
hand-edited `settings.json` cannot inject shell syntax.

## Split

| Concern | Owner |
| --- | --- |
| Storing `environment.variables` and editing it | Shell (Flutter) |
| Merging user variables into the launch environment | Compositor |
| Applying them to the compositor process and importing them into the session | Compositor (DRM backend) |
| Starting applications with that environment | Shell (Flutter), `AppLaunch` |
| Built-in session variables (`WAYLAND_DISPLAY`, `DISPLAY`, `PATH`, `XDG_*`, `DESKTOP_SESSION`, `GDK_BACKEND`, `QT_QPA_PLATFORM`) | Compositor |

## Desktop identity

`XDG_CURRENT_DESKTOP` stays `veshell`: xdg-desktop-portal picks the first
`${desktop}-portals.conf` found, and it must keep using
`veshell-portals.conf` rather than another desktop's configuration.

Electron and Chromium do not query the Secret Service to find a keyring. They
guess a backend from the desktop environment and only recognise a fixed list of
names. `XDG_CURRENT_DESKTOP` takes precedence, with `DESKTOP_SESSION` as the
legacy fallback, so Veshell also exports `DESKTOP_SESSION=gnome`. That selects
their **libsecret** backend, not a GNOME-specific keyring: libsecret talks to
whatever implements `org.freedesktop.secrets` — gnome-keyring, KWallet, oo7, and
so on. Without the hint Electron selects `unknown`/`basic_text`, and Element
refuses to open with "Your system has an unsupported keyring".

A user who needs a native desktop backend instead of libsecret can override
`XDG_CURRENT_DESKTOP` in the environment-variable settings (for example
`veshell:KDE` together with `KDE_SESSION_VERSION=6`); the user value wins over
the built-in.

The shipped `veshell-portals.conf` also lists both Secret portal backends,
`gnome-keyring` first and `kwallet` as the fallback, so sandboxed applications
that use `org.freedesktop.portal.Secret` work on both GNOME- and KDE-based
systems.

## Toolkit backends

`GDK_BACKEND=wayland,x11` and `QT_QPA_PLATFORM=wayland;xcb` make GTK and Qt
applications prefer Wayland while keeping X11 as a fallback. An application
built only for X11 (Emacs with the GTK X toolkit rather than its pgtk build,
for example) asks its toolkit for an X display; a Wayland-only value makes the
toolkit refuse it with "cannot open display", even though Xwayland serves
`DISPLAY`. A user can still pin a single backend by overriding either variable.

## `PATH`

The launch environment carries the compositor's own `PATH`. Tracked launches
normally inherit the systemd user manager's environment, which is the system
default rather than the session's whenever the compositor was not started by
`veshell-session` — the development workflow (`cargo run` from a shell, or the
"Run Veshell as Window" launch configuration) is the common case. Forwarding
`PATH` explicitly keeps toolchains installed under the user's home
(`~/.cargo/bin`, `~/.local/bin`, …) available to launched applications, such as
an editor and the debug adapter it starts.

`PATH` is also imported into the session alongside the other built-in
variables, so D-Bus-activated services and xdg-autostart units see the same
value. A user setting may override it; removing the override restores the
`PATH` the compositor was started with.

## Precedence

A user variable overrides the compositor's built-in value for the same name —
that is the point of the setting (toolkit theme through `QT_QPA_PLATFORM` or
`QT_STYLE_OVERRIDE`, driver selection, `XDG_*`, …).

`WAYLAND_DISPLAY` and `DISPLAY` are the exception. They are derived from the
socket and XWayland display this compositor actually owns, so a user value is
ignored: overriding them would leave every launched application unable to
connect. They are therefore always reported from the live session.

`DISPLAY` is set as soon as Xwayland is spawned, before it is ready: its sockets
are bound by then, and an early client waits for the server. The session's
import follows, so systemd and D-Bus started applications receive it as well.

## Scope and timing

- Changes affect applications and services started **after** the setting is
  saved. Already-running applications keep their environment, and a
  D-Bus-activated service that is already running keeps the environment it was
  activated with until it restarts.
- On a change the compositor updates its own environment and re-imports the
  names into the systemd user manager and the D-Bus activation environment, so
  new activations, xdg-autostart units and external launchers pick up the new
  values without a logout. A removed variable is unset in the systemd user
  manager too; D-Bus activation has no portable "unset", so a D-Bus-activated
  service that already ran keeps the old value until the next session. A change
  that alters nothing skips the re-import entirely.
- The nested (winit) backend never imports into the host session: it is a
  development backend, not a session compositor.
- Only a `--session` run imports. A DRM run without it (a debug build started
  from a TTY) shares the user's systemd user manager and D-Bus activation
  environment with the login session but has no session wrapper to undo the
  import, so importing would point the live session's new services and
  xdg-autostart units (an input method, a portal) at a display that dies with
  the debug run. Applications such a run launches still get its variables
  through `systemd-run --setenv`.
- Names must be portable POSIX names (`[A-Za-z_][A-Za-z0-9_]*`); the editor
  rejects malformed or duplicated names before writing, and the compositor skips
  any malformed name it finds in a hand-edited file.

## Session teardown

The compositor and the session wrapper import the session variables into the
systemd user manager and the D-Bus activation environment. Both outlive the
login: the user manager keeps its environment until the next login, and D-Bus
activation has no portable way to remove an entry. The wrapper therefore
undoes the import when the session ends, both from `veshell-session` and from
the `veshell-session-stop` `ExecStop`, so a clean logout and a crash are
covered alike:

- `WAYLAND_DISPLAY`, `DISPLAY`, `WAYLAND_SOCKET`, `XDG_SESSION_TYPE`,
  `XDG_CURRENT_DESKTOP`, `XDG_SESSION_DESKTOP` and `DESKTOP_SESSION` are
  unset from the systemd user manager;
- the desktop/session identity (`XDG_CURRENT_DESKTOP`,
  `XDG_SESSION_DESKTOP`, `DESKTOP_SESSION`) is reset to empty in the D-Bus
  activation environment.

A leftover Veshell identity (an `XDG_CURRENT_DESKTOP` starting with `veshell`)
is not harmless: the next desktop's xdg-desktop-portal selects
`veshell-portals.conf` from it, forwards `FileChooser` to the Veshell backend,
which is not running there, and every file picker fails until the portal is
restarted. `veshell.portal` is scoped
with `UseIn=veshell` so the backend is never offered to another desktop either.

## Invariants

- A user setting never overrides `WAYLAND_DISPLAY` or `DISPLAY`.
- The reported launch environment always contains the built-in session
  variables, with user values layered on top.
- Only valid, non-duplicated names reach `settings.json`, and only valid names
  are forwarded to the launch environment or the session import.
- A variable removed from the settings is unset from the compositor's
  environment and from the systemd user manager; a removed override of a
  built-in variable (`XDG_*`, `DESKTOP_SESSION`, `GDK_BACKEND`,
  `QT_QPA_PLATFORM`) is restored to its default instead.
- A settings change never mutates the environment of an already-running
  application or service.
- The nested backend does not touch the host session's environment.
- Only a `--session` run imports into, or unsets from, the systemd user manager
  and the D-Bus activation environment.
