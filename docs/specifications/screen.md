# Screen

## Description

a Screen represent a portion of a Monitor where we want to render Veshell. Monitor usually contain a single Screen but for ultra-wide monitor it could be usefull to be able to split it in several Screen.

## Properties

int x;  
int y;  
int width;  
int height;  
List<[Workspace](workspace.md)> workspaceList;

## Workspace list

A screen's `workspaceList` always ends with an empty workspace: that trailing
slot is how a new workspace is created, and the only way to create one on the
screen. Whatever leaves a non-empty workspace last (a window opened in the
last workspace, a removal, a reorder, a workspace dragged to another screen),
a fresh one is appended. The screen drops the redundant trailing slot when the
workspace before it becomes empty while the user is elsewhere, unless that
workspace got a window back or the slot was selected in the meantime.

The invariant also holds across a restart. A persisted list can end with a
non-empty workspace (for example when the previous session removed the
redundant blank); restore normalizes it before the screen builds by appending a
fresh empty workspace, so the last slot is usable immediately instead of only
after the next workspace change.

## Merged screens

A monitor is split into slots (`ScreenConfiguration`, one per side-by-side
part). A slot shows its main screen, and any number of screens merged with it
(`mergedScreenIds`): the workspaces of all of them are stacked as one list, the
main screen's first. It is how the applications of an unplugged monitor stay
within reach on the one left, without giving up its own screen.

- **Each screen stays itself**: its workspaces, its blank last one, its
  selection and its name. Merging and unmerging move nothing between screens.
- **One screen is in view** (`ScreenConfiguration.activeId`), on its selected
  workspace. It is the slot's focused screen, and the one the pointer is on
  (`placementScreenProvider`): new windows, notifications, the overview and the
  hotkeys go to it. Focusing a merged screen that is not in view, to reveal one
  of its windows for example, brings it into view.
- **Navigation crosses from one to the next** (`SlotNavigation`): past the last
  workspace of a screen comes the first of the next one, for the hotkeys, the
  swipes and scrolling over the panel. A tile moved up or down goes along; alone
  in the first or last workspace of its screen, it lands in a workspace of its
  own at the near end of the next screen.
- **Zen mode is the main screen's** for the whole slot, so the panels do not
  come and go from one screen to the other.

### Choosing the screens

The screen menu lists every screen:

- **The tick box** is checked for the screens of the slot the menu belongs to.
  Ticking another merges it here, without changing the workspace in view; it
  leaves the slot that showed it, which closes if it was alone there. Another
  monitor left with none takes a free screen, or a new one. Unticking hides a
  screen; the last one of a slot cannot be unticked.
- **Selecting a screen** shows it in place of the one in view, as it does
  without merging: two screens both shown trade places. One already merged here
  only comes into view.
- **Changing the number of screens** goes back to the slots the user last had
  with that number, on that monitor: their screens, in order, merged or not, and
  their sizes (`MonitorConfiguration.layoutForScreenCount`). Two slots can show
  other screens than three. The first time, one more slot takes the last merged
  screen out, or shows the first screen no monitor shows, or a new one; one
  less hides the last slot.

Any change the user makes to the slots is saved for their number. A screen going
back to its monitor is not such a change. A saved screen that was deleted, or
that another monitor shows, is left out when its layout comes back; a slot left
empty takes one of the screens shown until then, else a hidden or new one.

### Applications on hidden screens

When a monitor is unplugged while applications run on its screens, a notice next
to the screen menu's button says how many applications are still open on hidden screens
(`HiddenApplicationsNotice`). **Show here** merges these screens into the slot.

It shows in the slot under the pointer, or in the first one left when the
pointer's monitor is gone. It stays until it is dismissed or the menu is opened,
and leaves by itself once no application is hidden any more. It comes back only
when another monitor with applications is unplugged. A screen the user hides,
from the screen menu or with a hotkey, is not announced. The count on the button
shows in every case.

## Zen mode

A screen's `zenMode` (persisted with the screen) hides its panels: the screen
panel slides out to the left and each workspace's panel slides out to the top,
both leaving only their 2 px selection line in view (`ZenCollapse`), so the
selected workspace and tile still show. The Helm button at the top of the
screen panel and the status bar (top panel, notch or vertical panel) collapse entirely. The space the panels gave up goes to the workspaces, so
their windows grow. Collapsed panels take no pointer or focus.

It is toggled per screen by the `layout.toggleZenMode` hotkey (`Super+Z` by
default) on the focused screen, or from a screen's options in the screen menu,
whose list marks a screen in zen mode next to its monitor.

## Status bar

A screen's `showStatusBar` (persisted with the screen, on by default) tells
whether it shows the status bar that the `theme.statusBar` setting draws, in any
of its styles. Hidden, the bar slides out and gives its room back: the
workspaces grow under a top panel, the visible tile picker moves to the edge in
place of the notch, and the workspace list takes the height of the vertical
panel's items. Zen mode hides the bar whatever this is set to.

It is toggled by the `layout.toggleStatusBar` hotkey (`Super+B` by default) on
the focused screen, or from a screen's options in the screen menu. Both do
nothing while `theme.statusBar` is `none`, and the menu has no entry for it.
[Merged screens](#merged-screens) share the main screen's, as for zen mode.

## Focused screen

`focusedScreenProvider` holds the screen that currently owns focus, or `null`
while no screen exists. It is reconciled against `screenManager`'s live screen
set:

- A still-valid focused screen is preserved when other screens are created or
  removed.
- If the focused screen is deleted, focus moves to the first remaining
  screen; if none remain the value is `null`. `FocusedScreen` rebuilds from the
  screen set it watches, so `ScreenManager.removeScreen` does not touch it
  (reading it from there would be a dependency cycle).
- The value never points at a deleted screen and never throws.

Readers treat `null` as "nothing focused": a new window is left unplaced rather
than routed into a missing screen, unresolved notifications are not surfaced,
and `focusedMonitor` falls back to the first connected monitor.

### Keyboard and pointer

The focused screen is the one that holds the keyboard, and **a click moves
it**, never the pointer's motion alone (unless the focus follows the pointer,
see [below](#focus-follows-the-pointer)):

- The compositor gives a monitor the keyboard on the first button press over
  it (`focus_view_under_pointer`), before Flutter receives the press. Moving
  the pointer onto another monitor changes nothing for the keyboard. When the
  monitor holding the keyboard is unplugged, the monitor under the pointer (or
  the first remaining one) takes it.
- Within a monitor split into several screens, a press on a screen focuses
  it.
- When a screen takes the keyboard back, its selected workspace's selected
  tile takes it too (`WorkspaceFocusable`), and a press on the selected tile
  re-takes it as well: Flutter's focus must never stop at the workspace while
  the compositor gives the window the keyboard, or the keys a client expects
  (Tab, arrows, Space, Enter) drive the shell's focus and controls instead of
  reaching the window.

What surfaces without being asked for follows the pointer instead:
`placementScreenProvider` is the screen the pointer last entered (falling back
to the focused screen). It places new windows and unresolved notifications,
the system notifications (volume, brightness), trusted prompts and the lock
screen's password field (through `focusedMonitor`), and decides which screen
touchpad swipes act on. A prompt that takes the keyboard moves the keyboard's
monitor to it.

The shell's hotkeys follow the pointer too. A Super chord bound to a screen
action (navigation, moving or closing a tile) and the Super tap that toggles
the overview act on the screen under the pointer: when the keyboard is on
another screen, that screen takes the keyboard first, as a click on it would,
and the action runs there once it has. System hotkeys (volume, brightness,
media, keyboard layout, lock, the key display) act wherever the pointer is
and move nothing. Plain-key bindings (Enter for `navigation.activate`) belong
to the focused widget and never follow the pointer. The shortcut manager
(`VeshellShortcutManager`) implements this.

### Focus follows the pointer

With `mouseAndTouchpad.focusFollowsMouse` (off by default), crossing into a
screen or a tile is enough, without a click (`FocusFollowsMouse`). It works as
in Niri: on each motion, what lies where the pointer was is compared with what
lies where it is now, both in the current layout, and the keyboard follows when
they differ.

- Crossing into a screen gives it the keyboard, its monitor included.
- Crossing into a tile selects it in its workspace, so one of the tiles shown
  side by side takes the keyboard. Windows floating in one tile are still
  raised and focused by a click.
- A still pointer moves nothing, and neither does motion within a tile: a tile
  that slid under the pointer (keyboard navigation, a swipe, a new window)
  takes the keyboard once the pointer crosses into it, and a tile selected with
  the keyboard keeps it until then. A crossing counts while the tiles slide
  too, except into a workspace sliding out.
- While a button is held (a drag, a text selection, a held tile), the window
  holding the keyboard has a menu open, or the overview covers the tiles, the
  focus stays. What the pointer crossed into meanwhile counts on its first
  motion afterwards (Niri waits for another crossing), unless a tile was
  selected otherwise since: launching an application from the overview gives
  it the keyboard, wherever the pointer ended up.
- A prompt (a dialog, a menu of the shell, a capture prompt, the display
  confirmation, the lock screen) keeps the keyboard while it is open. When a
  click took it to another monitor, crossing back gives it to the prompt again,
  not to the screens under it.
- All pointing devices move one pointer: changing device crosses nothing.
