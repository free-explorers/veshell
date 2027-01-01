# Matching Algorithm

## Goal
Having application tiles is a key feature of Veshell. It allows users to have a consistent experience across reboots and app restarts.
To do so we need to be able to assign a new application session to an already existing window placeholder.

## Considered Scenarios
The challenge come from the fact that there is no way to predict how an application will behave while starting and therefore we need to be able to detect and handle different scenarios.

For each scenario, the signals below are listed from the most reliable to the weakest fallback. A signal that is unavailable (or not specific) falls through to the next one.

### Single Window: one Persistent placeholder receives a single Wayland surface
This is the most common scenario. The application starts (or is already running) and creates a single Wayland surface that must be assigned to its Persistent placeholder.
Dialog and child windows are handled separately, see [Dialog / Child Window](#dialog--child-window).

Signals, in order of reliability / fallback:
1. Tracked launch provenance — the placeholder that launched the application.
2. Waiting placeholder — the placeholder armed at launch and expecting a surface.
3. Application identity — desktop-entry-resolved `appId` matching an existing placeholder.
4. Window title — matches the placeholder's stored title.
5. Process grouping — same `pid` or `app-*.scope` cgroup.
6. Fallback — no matching placeholder: create a new application tile in the
   selected workspace of the focused screen. While that screen's
   [Overview](overview.md) is open, the user is working there instead: the
   window opens in it as an ephemeral window, appended to its content and
   selected, as if launched from its search (a fullscreen-like window still
   gets its own `game` tile). The tile joins the overview before the window is
   attached to it, so a window the user asked for (`navigationRequested`, for
   example from a tray item) is revealed there.

### Sequential Windows: Application that when launched create multiple windows sequentially
For applications that have a splash screen or a loading screen. The application starts and creates a new Wayland or XWayland window, then it creates another window.
Here we don't want to create two different Application tile but instead display them sequentially in the same Application tile.
The difficulty here is that the lifetime of each windows can overlap.

Signals, in order of reliability / fallback:
1. Tracked launch provenance — both windows inherit the launch cgroup, so they belong to the same tile.
2. Explicit protocol relations (`parent`, `xdg_activation_v1`) — the second window is usually opened by the first.
3. Process grouping — same `pid` / `app-*.scope`.
4. Application identity — same `appId`, confirming the same tile.
5. Window title — used to choose which overlapping surface to display, by matching the tile's title.
6. Order and time — the first mapped surface is presumed transient; once it closes the tile settles on the best remaining match.

A splash or updater is usually the first window and reports a fixed size. While
it is the only window the tile has gathered, the burst does not settle: it keeps
the waiting bonus armed and waits for the real window, so the real window is
collected and redistributed by title instead of being mistaken for a further
opening. The wait is bounded, so an application whose final surface really is
fixed-size still settles with that surface as its own window. See
[Settle](#flow).

### Parallel Windows: Application that when launched create multiple windows in parallel to restore a session
Applications that create several windows when launched to restore previously opened windows. Typically for browsers or IDEs or documents viewers.
In this case however we want to restore each surfaces in its own Application tile.
Child and dialog surfaces encountered during the burst are routed first by [Dialog / Child Window](#dialog--child-window) and never claim a tile.

Signals, in order of reliability / fallback:
1. Application identity — same desktop-entry-resolved `appId`, defines the peer set of placeholders.
2. Window title (specific) — the discriminator between the peer placeholders. This is the key signal: the native window goes to the placeholder whose stored title matches it, regardless of which placeholder was launched.
3. Tracked launch provenance — the launch/instance the whole set belongs to (when launched through a placeholder).
4. Process grouping — same `pid` / `app-*.scope`, confirming a single instance.
5. X11 `windowClass` / `startupId` — additional identity when available.
6. No placeholder matches — attach as a dialog of the closest placeholder. Never create a new placeholder automatically: placeholders are user-created only (app launcher, or manual conversion of a toplevel/dialog).

### Dialog / Child Window: a window opened on behalf of another
An application opens a transient window (dialog, modal, About, file picker), or a helper process opens a window on the application's behalf.
In this case the window must attach to the owner's tile instead of opening a new one.

Signals, in order of reliability / fallback:
1. Client-declared `parent` (`xdg_toplevel.set_parent`, X11 transient) — authoritative, makes the window a dialog of the parent's tile.
2. `xdg_wm_dialog_v1` hint (`Dialog`/`Modal`) — authoritative.
3. Window shape — `min == max` on both axes (fixed-size) **with a resolvable owner relation** strongly suggests a dialog.
4. `activatedBy` (`xdg_activation_v1`) — an "opened from" relation, not a dialog marker on its own: it only says the window was opened from another. Only the opener the requesting client **declared** is recorded; a token that declares no surface records no relation (see [Dialog routing](#dialog-routing)). During a launch burst it is an owner hint (it picks the owner when the window is a dialog for other reasons); once the burst has settled it does route an otherwise regular toplevel as a dialog of the window it was opened from.
5. Process grouping — same `pid` / `app-*.scope` as the owner.
6. Tracked launch provenance — the helper inherits the launch cgroup.
7. Fallback — attach as a dialog to the best-matching tile rather than a standalone tile.

## Signals available
In order to help us match the surfaces and the application tiles use the following datas.

None of these signals is authoritative on its own, and every one may be absent, late, or misleading depending on the application and the toolkit it uses.

### Client / protocol signals

- **Application ID (`appId`) / X11 `WM_CLASS`** — always available, medium reliability.
  - Source: `xdg_toplevel.app_id`; X11 class and instance.
  - Notes: can be hollow or a helper identity (`electron`, runtime names) and can change after the window is mapped. Normalised to a desktop-entry id when possible (Flatpak/Snap, desktop database, binary name, case-insensitive `StartupWMClass`). Primary application-level identity.
- **Window title (`title`)** — usually available, but often only after the first commit; high reliability when specific, none when generic.
  - Source: `xdg_toplevel.title`; X11 title.
  - Notes: frequently the only signal that distinguishes several tiles of the same application (see [parallel windows](#parallel-windows)). Generic during startup (`Code - OSS`), then becomes specific; can change repeatedly. The cost is graded by the longest common substring relative to the shorter title, so a title that only changed in its volatile parts (an unread count, a collapsed page title) still counts as a near match, while a short or generic title stays a weak signal. A window title that covers less than half of the stored title and is contained in it is the application name, not an instance identity: it never replaces a tile's stored matching title and cannot outrank a sibling's specific match. The reverse is not penalized: a tile that only stores its desktop-entry name keeps the graded near match against a specific window title, so a fresh tile does not lose its windows to siblings sharing the application suffix. The tile's displayed title always follows the live window. A restored session can keep reporting the generic title for a few seconds while its renderer restores the workspace (see [Settle](#flow)); when the specific title arrives, the window may be re-associated within its launch burst.
- **Process ID (`pid`)** — always available; weak as an identity, strong as a join key.
  - Source: Wayland client credentials; X11.
  - Notes: multi-process applications report helper pids and the launched pid usually differs from the window pid. Mainly used to join the process-based signals below.
- **Parent (`parent`)** — only when the client sets it; authoritative when present.
  - Source: `xdg_toplevel.set_parent`; X11 transient; `xdg-foreign`
    (`zxdg_imported.set_parent_of`).
  - Notes: declares the owning toplevel and marks the window as a dialog of that owner's tile. Many toolkits (Electron) never set `xdg_toplevel.set_parent`. Out-of-process dialogs declare it through `xdg-foreign` instead: Chromium/Electron renders its native GTK dialogs (About, message boxes) in GTK, exports its toplevel, and GTK imports that handle and calls `set_parent_of`. The compositor advertises both the v1 and v2 importer so that relation reaches matching as a client-declared `parent`, exactly like an in-process one. Kept strictly separate from `activatedBy`.
- **Activated by (`activatedBy`)** — only when the client uses the protocol; high reliability as an "opened from" hint, none as a dialog signal.
  - Source: `xdg_activation_v1` token (`surface`, `serial`).
  - Notes: the surface the requesting client **declared** as the opener of this window, often its owner. Used only to pick a dialog's owner, never to turn a regular toplevel into a dialog. Recorded independently of `parent`, so a window can have both. Not universal.
  - The compositor records it only from the token's declared `surface`; when a
    client requests activation without declaring one, **no** relation is
    recorded. It used to fall back to the keyboard-focused surface, but for
    programmatic windows (a browser restoring its session) that meant "whatever
    was focused", misattributing the window as a dialog of an unrelated tile.
    If dropping the fallback proves to lose useful same-application hints, the
    fix is to scope the fallback to the focused surface of the *same*
    application, not to restore it unconditionally (see
    [Dialog routing](#dialog-routing)).
- **Dialog hint** — only when the client uses the protocol; authoritative when present.
  - Source: `xdg_wm_dialog_v1` (`Dialog`/`Modal`).
  - Notes: distinguishes dialogs and modals from regular windows. Used by e.g. GTK, not by Electron.
- **Startup ID (`startupId`)** — X11 only; low reliability.
  - Source: X11.
  - Notes: rarely set; mostly absent for native Wayland clients.
- **Geometry hints** — always available; medium reliability.
  - Source: committed `min`/`max` size and modal state.
  - Notes: `min == max` on both axes indicates a fixed-size window; modal is a dialog indicator.
- **Fullscreen / output size** — available once negotiated; high reliability.
  - Source: committed xdg `Fullscreen` state, X11 `_NET_WM_STATE_FULLSCREEN`, and the window geometry.
  - Notes: a fullscreen toplevel is a top-level application surface, not a dialog.
    The shell also treats a window whose geometry matches a connected monitor's
    logical size (physical mode ÷ fractional scale) as fullscreen-like, so a
    client that fills the screen without requesting the protocol is handled the
    same way. See [Extract to tile](#extract-to-tile).
- **Role and popup parent** — always available; authoritative.
  - Source: `xdg_toplevel` / `xdg_popup`.
  - Notes: popups and menus belong to their parent surface and never become tiles.

### System signals

- **Application cgroup (`app-*.scope`)** — medium-high reliability.
  - Source: `/proc/<pid>/cgroup`.
  - Notes: per-application, not per-window; useful to relate helper processes. Shared wrapper/session scopes are not reliable.
- **Tracked launch cgroup (`veshell-launch-<tile-uuid>-<launch>.service`)** — high provenance.
  - Source: the shell's own launcher.
  - Notes: attributes any descendant process of a tracked launch to the launching tile, including helper processes that report another app id. The tile uuid is part of the unit name, so a tile is recognized from a process cgroup alone — no lookup table — across relaunches and shell restarts. A single-instance application keeps the cgroup of its first launch, so relaunching it (which only asks the running instance to open a window) does not lose attribution.
- **Flatpak / Snap application id** — high reliability.
  - Source: `/proc/<pid>/root/.flatpak-info`, `/proc/<pid>/attr/current`.
  - Notes: authoritative application identity for sandboxed applications.
- **Binary name** — low reliability.
  - Source: `/proc/<pid>/comm`.
  - Notes: last-resort application identity when nothing else resolves.
- **Desktop entries** — high reliability.
  - Source: freedesktop database.
  - Notes: maps an application id to a desktop-entry id, name, exec and categories; used to normalise identities.
- **Focus / activation history** — medium reliability.
  - Source: shell.
  - Notes: records which tile or surface the user recently acted on.
- **Wall-clock time** — informational.
  - Source: shell.
  - Notes: used to bound how long an association may still change.

### Shell / persisted signals

- **Tile identity (`appId`, stored title, `windowClass`, `startupId`, custom exec)** — high reliability if kept stable.
  - Notes: the reference an incoming window is compared against. Must represent the tile durably and must not be overwritten by whatever the currently displayed window reports.
- **Tile placement (workspace, screen) and display mode** — high reliability.
  - Notes: persisted across restarts.
- **Waiting / expecting state after a launch** — medium reliability.
  - Notes: marks the tile that launched an application; currently cleared as soon as a window attaches.
- **Launch cgroup prefix (pid → tile)** — high reliability as long as the launch cgroup exists.
  - Notes: links a running process to the tile that started it by matching the
    `veshell-launch-<tile-uuid>-` prefix in `/proc/<pid>/cgroup`, derived from the
    tile id rather than stored. It does not depend on the `systemd-run` supervisor
    process: a bootstrapper can hand over and return while the application keeps
    running (Steam does), and the same tile relaunching the application starts a
    new unit while the running instance keeps the first one's cgroup.
- **Current window ↔ tile map** — high reliability.
  - Notes: existing associations, used to detect and avoid double assignment.

All of these are observed on the live surfaces and, where meaningful, mirrored on the application tile so that a new session can be matched against the previous one. Only durable identity should be stored on the tile; transient display data must not overwrite it.

## Matching Algorithm

### Principles

- **Gather, then decide by title.** The clicked tile collects the whole launch
  burst (its waiting bonus stays armed for the duration), and only once the
  burst has settled and titles are final is ownership decided by title. There
  is **no priority for the clicked tile in keeping**: a sibling whose stored
  title matches a window takes it.
- **Order independence.** The mapping order of a burst is not stable and must
  not influence the result; exact ties are broken by a fixed, reproducible key.
- **No automatic placeholders.** Extra windows never create a
  `ApplicationTile`. Placeholders are created only by explicit user action
  (app launcher, or manual conversion of a toplevel/dialog). A leftover window
  spreads to an empty same-app sibling, or becomes a dialog when none is free.
- **One displayed surface per tile.** A tile may own several native windows
  (sequential splash/overlap): it displays the best-matching one and spreads or
  dialogues the rest.
- **Dialogs stay visible.** A dialog is attached to its owner tile and rendered
  above the tile's displayed surface, never hidden.
- **Fullscreen-like surfaces are tiles.** A fullscreen window, or one whose
  geometry matches a monitor's logical size, is a top-level application surface.
  A relation (activation, provenance, process sibling) must not turn it into a
  dialog: it is extracted to its own tile even when it was opened from another
  window. See [Extract to tile](#extract-to-tile). A fullscreen-like window
  with no relation and no matching tile (a game Steam launches without an
  `activatedBy`) gets a new tile in `game` mode as well; the check runs once,
  when the window maps, so a window that goes fullscreen later (a browser's
  F11) keeps its tile's mode.
- **One redistributor, displayed window included.** The same pass runs for the
  clicked tile at its burst settle and for any other tile with an overflow. No
  tile — launched or not — keeps a window it does not fit.
- **Burst first, then further openings.** Relations (`activatedBy`, tracked
  provenance, process sibling) are owner hints while a launch burst is still
  gathering, so the burst can collect and redistribute its windows. Once the
  burst has settled (and no longer [reopens](#late-windows)), a window opened
  from an owned window attaches as a dialog of that window instead of being matched onto an empty sibling. A relaunch of a
  running single-instance application through a placeholder is a fresh burst, not
  a further opening: the already-running process keeps the first launch's tile
  (and its windows may report no relation or point at the already-assigned tile),
  so the signal is the clicked placeholder still gathering a launch for that
  application — its waiting bonus then wins the ordinary match.
- **A stored identity follows the displayed window.** Once a tile has settled
  (single window, not gathering), it adopts the title, class, startup id and pid
  of the window it displays; the tile's desktop-entry `appId` is preserved. An
  empty tile keeps the identity of the last window it showed, so a relaunch
  finds it again. The identity is never refreshed mid-burst: the displayed
  window is transient then and adopting it would overwrite the title the
  redistribution matches against.

### Flow

1. **Launch and gather.** The user launches a tile. Its waiting bonus stays
   armed for the whole burst, so every native window of the burst attaches to
   the clicked tile first.
2. **Settle.** Once the burst has been quiet for a while, ownership is
   decided; no dispatch decision is taken before that. Every window and every
   title change starts the wait again, for at most 1.5 s after the latest
   window: a title that never stops changing must not hide the others. It should outlast the gap an
   application leaves between its startup windows, which depends on the
   application and the machine (see [Settle wait](#settle-wait)); a window that
   comes later still [reopens the burst](#late-windows). The settle is
   deferred while the only window the gather has produced is fixed-size (a splash or updater) and no resizable
   window has arrived yet: applications map their transient helper first and
   the real window hundreds of milliseconds later, and settling on the helper
   alone would make the real window a further opening (see
   [Dialog routing](#dialog-routing)). The deferral is bounded (currently 2 s)
   so a genuinely fixed-size final surface still settles as the tile's own
   window rather than becoming a dialog.

   A restored session can keep the generic application title for longer than
   the wait: VS Code maps every restored window as `Code - OSS` and only
   reports the workspace title once its renderer has restored it, a few
   seconds later (within 3 s of the settle). The burst
   still settles and spreads windows so they are all visible, but the
   ownership of a window that cannot be told apart yet stays provisional,
   under strict conditions:
   - only windows whose title at the settle is empty or generic relative to
     another burst tile's stored title (so a fresh tile storing the
     application name still qualifies), only among the tiles the burst
     settled across (all of them again when it is [reopened](#late-windows)),
     and only while the window is still displayed directly by one of them
     (never once it became a dialog or was moved elsewhere);
   - only after the gather has finished, and for at most
     `MAX_TITLE_REASSOCIATION_TIME_MS` after the settle;
   - never once the user has clicked, tapped or typed into the window or a
     dialog of its tile, including before the settle.

   Under those conditions every title change re-runs the comparison, and the
   window moves to a strictly better burst tile; when that leaves the source
   tile empty, the destination settles at once and hands back whatever it was
   displaying in the same frame, so the tile the window left never falls back
   to its placeholder in between. A comparison that does not move the window
   keeps it pending, since the first specific title can be transient. Generic
   startup titles are never adopted into a tile's matching title, so the
   discriminator is still available when the real title arrives. A window
   whose title was already specific at the settle (a terminal changing
   directory, a browser navigating, a renamed document) never moves between
   tiles on a title change.
3. **Redistribute by identity, displayed window included.** For each owned
   window, a sibling whose match cost is strictly lower (principally a stored
   title match; provenance/process-sibling recovery also counts) wins it,
   strongest first, destinations deduped; a taken destination falls through to
   the next best. Equal cost keeps the window where it is. The gather `waiting`
   bonus is excluded from this comparison: it only decides where a burst is
   *collected*, never settled ownership, so a sibling that is itself still
   gathering cannot outrank the tile that has just settled and make the window
   bounce from one settling tile to the next. Within a tile that owns several
   windows, the displayed one is chosen by the same identity cost plus a penalty
   for fixed-size windows: the application's real (resizable) window wins over a
   transient fixed-size helper such as Discord's updater, which is then the
   leftover to turn into a dialog. That penalty orders windows only inside the
   tile; the matcher and the sibling comparison stay on the unpenalised cost.
4. **Spread leftovers.** A window left without a better home is moved to an
   empty same-app sibling if one exists, instead of becoming a dialog.
5. **Dialog only when no sibling is free.** A leftover that finds no empty
   sibling becomes a dialog of its tile.
6. **Reopen when emptied.** If the clicked tile had received a resizable window
   and its windows all went to other tiles, it reopens one window, bounded to a
   single attempt; windows closed while the burst gathers do not count. A
   launch that never produced a window is never relaunched, and neither is one
   whose only window was fixed-size (a splash/updater or a genuinely fixed-size
   final surface): losing it to a close is not a mis-dispatch to recover from.

### Settle wait

The wait is learned per application, on the machine: 1.5 times the longest gap
of a launch, over its latest 10 launches, between 200 ms
and 1.5 s. An application without a history waits 200 ms. The longest gap counts,
not the average: the slow launch is the one that goes wrong.

- Launches that start the application and those of an application **already
  running** (it shows a window on some tile) have separate histories. The
  latter open a window or two and would otherwise push out the slow session
  restores. An application running without a window counts as starting.
- Windows and titles are on one timeline, as both start the wait again and both
  decide. Every gap counts up to the last window, or the last title that first
  matched a window with a tile: an application may go through several titles
  before, and its own name matches none while a tile stores a title that
  contains it. The ones after (a page loading, an unread count) decide nothing.
- A gap over 1.5 s ends the measure: no wait covers it, and a longer one would
  only hide windows. Late windows and the provisional ownership above cover it
  (VS Code titles can take seconds).
- A window that came after a settle only counts if it ended on a tile rather
  than as a dialog, as the user may have opened it. Its title does not matter:
  some applications never restore theirs. Fixed-size windows are left out, and a launch
  from a private tile is not remembered. Remembered 3 s after the last settle.
- Kept in `launch_burst_timing`; the matching log tells the wait of each launch
  and what it taught.

### Late windows

A window that comes within 3 s of the settle, from the same launch, reopens the
burst: it is gathered on the clicked tile, and everything is redistributed once
quiet again. The application's tiles are then compared by what they stood for
*before* the burst, so the late window can still take its tile from a window
that was spread there.

Nothing tells such a window from one the user just opened, and nothing needs
to: the redistribution only gives it a tile it matches strictly better or an
empty one of its application, and makes it a dialog otherwise. What the user
did meanwhile does not matter either, and the focus stays on the tile in view.

It does not apply to a window with a parent, a modal hint or a fixed size, to a
fullscreen-like one, nor when the application has a single tile: those follow
[Dialog routing](#dialog-routing) at once.

When a starting application's windows all went to other tiles, the clicked tile
waits 1.5 s for a late one before it launches the application again.

### Dialog routing

A window is routed to a dialog before ordinary matching when it has a
client-declared `parent`, a modal hint (`xdg_wm_dialog_v1` Modal / X11 motif
modal), or a fixed size **with a resolvable owner relation** (parent,
tracked-launch provenance or process sibling) — a lone fixed size never turns a
regular toplevel into a dialog. `xdg-foreign` counts as a client-declared
`parent`: when Chromium/Electron shows a native GTK dialog, GTK imports the
exported toplevel handle and calls `zxdg_imported.set_parent_of`, and the
compositor records the relation on the dialog (`xdg_foreign.rs`), so an About
box opened from one of several windows of a single-instance application attaches
to that window's tile instead of being guessed from the shared process. The
activation relation (`activatedBy`) is not a
dialog marker while the launch burst is gathering: during the burst it only says
the window was opened from another, so the window goes through normal matching
and the burst can collect and redistribute first. **Once the burst has settled,
any owner relation on an otherwise regular toplevel — `activatedBy`, tracked
provenance or process sibling — turns it into a dialog of the window it was
opened from**, instead of landing on an empty same-app tile. The owner is
resolved by client `parent`, then `activatedBy`, then provenance, then process
sibling, falling back to the ordinary best candidate only for an authoritative
hint. Owner resolution always walks dialog chains up to the owning tile, so a
native window is never nested under another dialog. A parent, modal or activation
hint that arrives after mapping re-routes the already-matched window while it is
still inside its settle window. When the matcher had already turned the window
into a dialog of the wrong tile — an out-of-process GTK dialog is created before
its `xdg-foreign` parent arrives — the dialog is re-parented to the authoritative
owner instead of being left behind; it is the same native window and selection,
only its owning tile changes. Otherwise re-routing detaches the window from the tile
that had matched it first, which drops it from that tile's displayed set: a
native window is never rendered by two shell windows at once. The previous tile
falls back to its placeholder, and when the matcher had created it for that very
window and it owns nothing else, the tile is disposed instead of being left as a
stray empty placeholder the user never asked for. A splash or updater that maps
first does not
make the real window a further opening: while the only gathered window is
fixed-size the burst is still gathering (bounded), so the relation on the real
window stays an owner hint and the real window is matched onto the tile. The
helper then becomes the leftover that is turned into a dialog at the settle.

The `activatedBy` relation only ever carries the opener the client **declared**
(the `xdg_activation_v1` token `surface`). The compositor no longer falls back
to the keyboard-focused surface when a token declares none: for programmatic
windows that meant "whatever was focused", which attached a window as a dialog
of an unrelated tile (a browser restoring its session next to another focused
application). Such a window now carries no relation and is matched normally. If
this proves to lose useful same-application hints, the fallback should be
reinstated scoped to the focused surface of the **same** application rather
than unconditionally.

The shell declares an opener too, for a file the user opens from a window (a
[Web download](browser.md#downloads)): it starts the default application with a
token the compositor mints for that window (`opening_token`), in
`XDG_ACTIVATION_TOKEN` and `DESKTOP_STARTUP_ID`. The window activated with it
records the relation; so does the first window of a process started with it that
never activates one (X11 applications). A window that was there before the
token is focused and brought into view instead: the application shows the file
in it.

A window without a relation can therefore land out of view; the shell then
announces it instead of guessing its origin (see
[Windows opened out of view](notification.md#windows-opened-out-of-view)).

A window that is **fullscreen-like** is never turned into a dialog by a
relation. It is fullscreen (`Fullscreen` state / `_NET_WM_STATE_FULLSCREEN`) or
its geometry matches a connected monitor's logical size. A game launched from
Steam or a fullscreen player opened from a browser reports `activatedBy` to its
launcher; routing it as a dialog would hide it behind the launcher's tile. Such
a window is instead [extracted to a tile](#extract-to-tile). The client-declared
`parent` and the modal hint stay authoritative, so an explicit child or modal is
still a dialog, and a late activation hint never pulls a fullscreen-like window
back into its opener's tile.

Steam's **"Launching..." dialog** belongs to the tile whose game it launches.
Resuming a Steam game asks Steam to start it, and Steam shows that dialog
(titled in the user's language) until the game's window maps. It is a Steam
client window (class `steam`, drawn by `steamwebhelper` in Steam's own cgroup):
no relation ties it to the game's tile, provenance points at Steam's, and its
class vetoes the tile's `steam_app_<id>`. Steam gives it no hint of the game
either: its `STEAM_GAME` property is the client's own 769, its type `NORMAL`,
and it shares the group leader of every Steam window. What sets it apart is its
size, fixed at 600×286 (its X11 minimum and maximum size); Steam's other
windows are resizable or sized otherwise ("Sign in to Steam" is 700×440). While
a tile still waits for the first window of a launch Steam carries out, a Steam
window of that fixed size is attached as a dialog of that tile, the latest
launch first when several wait, so it shows over the game's placeholder. The
game's window then takes the tile through ordinary matching, and a late
activation hint does not pull the dialog back to Steam's tile.

A tile renders its dialogs through a **dialog area** (`WindowDialogArea`) that
wraps the tile's content, whether or not it has a main window: when the only
windows an application opened so far are dialog-like (for example an updater or
a splash that reports a fixed size before the real window appears) they are
shown over the tile rather than hidden behind its placeholder.

A tile that **loses the window it displayed** and is left owning exactly one
dialog that is a **regular toplevel** (`isExtractableDialog`: no client parent,
not modal, not fixed-size) promotes it back to being the tile's displayed
window — the dialog is detached from the dialog set and attached to the tile,
which then adopts its identity. This is the recovery for an application whose
transient first window the launch settled on (Sweet Home 3D's resizable
`win0`): the real window can attach as a dialog of that tile microseconds
before the transient closes, and without the promotion the tile would show
nothing and bury the application's main window in its own dialog area. A
genuine dialog — modal, client-parented or fixed-size — is never promoted: it
stays in the dialog area, shown over the tile's placeholder.

A native window can be attached to a tile as a dialog in two ways: the client
declares it a dialog (a client parent, a modal hint, a fixed size), or the shell
gathers it under a tile from a weaker relation (activation, launch provenance, a
process sibling). Only the second kind is tabbed.

Windows the shell attached but that are **regular top-levels** are tiled: a tab
bar lists them (in creation order) plus the trusted file chooser, and the
selected entry fills a panel that overlays the tile. The tile behind the panel
is blurred (`ImageFiltered`, the overview's recipe) and stops receiving pointer
events; the panel is a portion of the tile, leaving a margin through which the
blurred window stays visible. Each entry's tab is a tile's (`TileTab`), on a
pill: a tile shown over another has its own tab and menu there
(`ApplicationTileTab`), a dialog the same less what only a tile has, the display
mode and the saved context (`DialogWindowTab`). The selected one has **extract**
and **close**, which the menu has too, so a client-side-decorated dialog has an
extract affordance even though it draws no shell titlebar.

A window the **client declares a dialog** — a client parent
(`xdg_toplevel.set_parent`, X11 transient), a modal hint (`xdg_wm_dialog_v1`,
X11 modal hints), or a size that constrains both axes to a single value — keeps
the tile's previous floating presentation: a dim scrim over the tile with the
dialog drawn at its natural size, because stretching one of those to fill the
panel either distorts a fixed-size client or stretches a modal one beyond what
it was designed for. Such a dialog is not a tab; it floats above the panel, with
a shell frame (rounded corners and a drop shadow) when the client brings no
decoration of its own.

The area and the extraction action share one predicate
(`isExtractableDialog`), so a tab is always a regular top-level: every tab
offers **Extract to new tile**, and a floating dialog never does. A window can
move between the two presentations when a hint arrives late — the presentation
follows the `MetaWindow` live, while routing was decided when the window mapped.

The selection is kept per tile (`SelectedDialogForWindow`); a dialog that just
opened, or a chooser that just arrived, takes the selection, and a vanished
selection falls back to the newest remaining entry. The tile's single focus
node drives activation of the selected dialog
(`WindowWidget.activationTarget`), so switching to the tile sends the keyboard
to the dialog, not to the window behind it; a floating dialog, being on top,
keeps the keyboard over a selected tab. Game mode keeps ignoring dialogs over
its game; the chooser still shows. A game tile without a window shows them over
its placeholder, where they cover nothing: Steam's "Launching..." dialog shows
there until the game's window maps.

### Extract to tile

A native window can leave its owner tile and become (or join) a tile. This is
the path behind the dialog area's **Extract to new tile** action and behind
the automatic fullscreen-like exception in [Dialog routing](#dialog-routing).

Extraction matches the window against the **empty** persistent placeholders of
its application using the ordinary identity cost (`appId` gate, then stored
title, class, startup id) and picks the best, with the stable tie-break. The
tile the window is extracted from is excluded, so the window cannot simply
re-absorb there. Only when no empty placeholder matches is a new application tile
created, placed on the focused screen's active workspace. Occupied tiles are
never candidates: extraction adds a displayed surface, it does not merge into
another tile's window set. As everywhere else, placeholders stay user-created —
extraction only ever creates the single new tile it needs.

A newly created tile takes a display mode from the extraction: the automatic
fullscreen-like path defaults it to `game`, so a game or fullscreen player
extracted on its own starts in the mode that hands it the output. An existing
placeholder keeps its own persisted display mode, and a manual extraction uses
the normal default. The destination tile is then brought into view
(`bringWindowIntoView`): its screen is focused, the overview is hidden, its
workspace and tile are selected and the native window is activated. An
extraction is therefore never silent — the window the user pulled out (or that
was extracted automatically) is revealed wherever its tile lives.

### Tie-break

A deterministic tie-break is needed when two candidate placeholders are
indistinguishable on every signal (same stored title, class, startup id, pid)
or when two siblings match the same title. The destinations are then
equivalent, but the choice must not depend on the unstable map order, so it is
broken by a fixed key. The tie-break never overrides a better match.


