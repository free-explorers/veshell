# WorkspacePanel

## Description

a panel used to represent the current state of a [Worspace](workspace.md) displaying the list of tileable as tabs and providing inputs to control the layouts

## Scrolling

Scrolling over the panel, or over the status bar above it, selects the previous
(up, left) or next (down, right) tile of the workspace, the application
launcher included, with the steps of the [screen panel](screen_panel.md). A
tray icon under the pointer keeps the wheel for its application.

The tabs follow their selection: the selected tab is brought into view when
there are too many to show.

## Status notch

The panel ends with the visible tile picker. When the status bar is drawn as a
notch, the notch takes the end corner of the screen and the picker sits right
before it, the notch hugging its rounded end.

## Status bar items

The items are the same in the notch, in the top panel and in the
[screen panel](screen_panel.md#status-bar). Each has a tooltip,
and acts on its own state or opens the [Helm](overview.md) on its card, scrolled
into view and outlined for a moment.

| Item | Tooltip | Click | Secondary click or long press | Scroll |
|---|---|---|---|---|
| Clock | the full date | the Helm's notifications | | |
| Volume | the volume, or that it is muted | mutes or unmutes | the Helm's Volume card | changes the volume by 5%, up to 100%, and shows the tooltip |
| Microphone, only while an application records from it | the applications, the volume, or that it is muted | mutes or unmutes | the Helm's Volume card | as the volume |
| Battery | its charge and what it is doing | the Helm's Battery card | | |
| Keyboard layout | the layout's name | switches to the next layout | | |
| Ethernet, while wired | its state, speed and address | the Helm's Network card | | |
| Wi-Fi | the network, its signal and band, and the address | the Helm's Wi-Fi networks, opened (its card, with the radio off) | | |

Without a wired connection, Ethernet is only shown, as off, on a machine that has
no Wi-Fi. Wi-Fi is hidden while it is not connected and a wired connection is
shown instead.

The microphone is the one being recorded, the default one when several are. A
paused stream, a level meter, and a capture of what an output plays do not count
as recording. A muted microphone in use stays shown.

Scrolling over the other items selects tiles, as over the rest of the bar, or
workspaces in the screen panel.

## Tab widths

A tab is as wide as its title needs, up to a limit. When the tabs do not fit,
the widest are squeezed first, their titles ellipsized, down to 180 px; past
that the list overflows. While the pointer is over the tabs, they do not widen into
the room of those closed, so closing several in a row does not move the next
one away: they do once it leaves, or a tab is added. A tab showing buttons in place of its title (Web's
selected page) is never squeezed below what they need. A new tab grows out of nothing while the others give it
their room, so the list never overflows on the way to a row that fits.
