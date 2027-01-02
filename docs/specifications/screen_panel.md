# WorkspacePanel

## Description

a panel used to represent the current state of a [Screen](screen.md) displaying the list of workspace

## Scrolling

Scrolling over the panel selects the workspace above or below: one per wheel
notch, whatever the wheel speed, or per 80 px of touchpad travel. It stops at
both ends of the list, and is ignored while an item is dragged to reorder it.
Scrolling does not move the keyboard to another screen.

The list follows its selection: the selected workspace is brought into view
when there are too many to show.

## Status bar

With `theme.statusBar` set to `verticalPanel`, the panel ends with the
[status bar's items](workspace_panel.md#status-bar-items), one below the other,
right above the screen menu. Nothing sets them apart: they have the panel's
background and the colour of its buttons. The clock comes last, in the
system's monospace font (fontconfig's `monospace`): the hour above the minutes,
then AM or PM in a twelve-hour format, all at the same size. The tooltips open
beside the panel.

The items take at most half of the height left to the workspaces; past that they
scroll, the clock in view. They slide out with the panel in zen mode, and alone
when the screen [hides its status bar](screen.md#status-bar).

## Merged screens

When the slot shows several [merged screens](screen.md#merged-screens), the
panel lists the workspaces of each as a batch, the main screen's first. The
other batches follow without a gap, on a lighter background under a thin line.
A screen is taken out from the screen menu.

Each batch ends with its own `+`. The selection line is shared and slides from
one batch to another, and dragging a workspace into another batch moves it to
that screen.

## Workspace icons

Each workspace button shows an icon chosen by the `theme.workspaceIcon`
setting:

- `hybrid` (the default): the application's icon when the workspace holds a
  single application, whatever its number of windows; the workspace
  category's icon otherwise. Several applications with no recognised category
  share the button as in `application`.
- `category`: always the workspace category's icon; `System` when the
  category is unknown.
- `application`: always the applications' icons. The button is split between
  the up to four most present applications (most windows first, ties in order
  of appearance): the left and right halves for two, three wedges of a disc
  for three (the first on top), the quarters for four, in reading order. Each
  icon is drawn at full size and shows only the part of itself that falls in
  its share, with a thin gap between shares.

A native application's tile may show an icon of its own (a Web page's favicon,
`NativeApplication.icon`): the button then shows it in place of the
application's, and counts the tiles by it (`iconKey`). In `hybrid`, it does so
for a single site only, whatever its number of pages: from two on, a workspace
of Web pages shows Web's icon.

An empty workspace shows `+`.

A workspace with windows can have a fixed category: right-click (or
long-press) its button, then pick a category under **Workspace icon**. A fixed
category is shown in every mode and is kept with the workspace; **Automatic**
releases it and detects the category from the windows again. It belongs to
the windows it was chosen for: an empty workspace has no menu and takes no
fixed category, a workspace loses its own when its last window leaves, and one
saved on an empty workspace is dropped with its first window. An empty
workspace shows `+` whatever it held before.

## Moving a workspace to another screen

The same menu lists the other screens under **Move to screen**, those no
monitor shows included, each with its monitor if it has one. The workspace goes
to the end of the chosen screen's list, before its `+`, and is not selected
there. The entry is hidden when there is no other screen.
