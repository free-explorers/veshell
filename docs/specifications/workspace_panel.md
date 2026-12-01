# WorkspacePanel

## Description

a panel used to represent the current state of a [Worspace](workspace.md) displaying the list of tileable as tabs and providing inputs to control the layouts

## Scrolling

Scrolling over the panel, or over the status bar above it, selects the previous
(up, left) or next (down, right) tile of the workspace, the application
launcher included, with the steps of the [screen panel](screen_panel.md). A
tray icon under the pointer keeps the wheel for its application.

The tabs follow their selection: the selected tab is brought into view, clear
of the status notch, when there are too many to show.

## Tab widths

A tab is as wide as its title needs, up to a limit. When the tabs do not fit,
the widest are squeezed first, their titles ellipsized, down to 180 px; past
that the list overflows. A new tab grows out of nothing while the others give it
their room, so the list never overflows on the way to a row that fits.
