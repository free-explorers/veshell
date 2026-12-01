# Touchscreen

A touchscreen drives the shell and the applications directly: taps, drags and
several fingers at once. It is not turned into a mouse: the shell gets touch
pointers, and applications get `wl_touch`.

## Seat

The touch capability is advertised while a touchscreen is plugged in. Nested,
where the host's devices are unknown, it appears with the first touch.

## Where a touch lands

A touchscreen covers one output, whatever the others. On the DRM backend, it is
the first of:

1. The output udev configures for it (`WL_OUTPUT`, a connector name such as
   `eDP-1`). While that output is off, its touches are ignored.
2. The output of its physical size, within 10 mm. The built-in panel wins over a
   monitor of the same size.
3. The built-in panel (eDP, LVDS, DSI). While the machine's panel is off, the
   touches are ignored: they are not for another monitor.
4. Without a built-in panel, the first output.

Touches turn with the output's transform. On an output that mirrors another,
they land at the same relative spot of the mirrored one.

A touch belongs to the view it started in until it is lifted. Like a click, it
gives that view the keyboard before it reaches the shell.

## Who gets it

Flutter receives every touch and hit-tests it, like pointer input. Each touch is
a device of its own, with an id that is never shared with another touch:

- On a shell widget, it is an ordinary Flutter touch.
- On a client surface, the shell claims it for the surface (`touch_down`, with
  the touch's id and the surface's origin), and takes it out of the gesture
  arena, so no drag of the shell around the window takes it too. The compositor
  sends the client the down, whatever happened since, then the rest of the touch
  straight from the device. A quick tap may end before the claim: the last 16
  such touches can still be claimed.

A surface the compositor places (a floating window, a popup) may move under the
touch: the client's coordinates follow it.

A client that starts a drag and drop gets the up after the drop.

While one client holds a touch, further fingers on any client surface go to the
same surface.

A press on a surface activates its window as a click does. The claim precedes
the activation, which must know whether the press is on a popup.

| Mode | Touches |
| --- | --- |
| Locked | Only the lock screen gets them. Locking cancels those of clients. |
| Gaming mode | On the game's output, straight to the game. |
| Screenshot selection | The first finger drags the selection; others do nothing. |
| Floating move or resize | The press that started it drives it, a finger or the pointer; other fingers and the pointer do nothing to it. Its client sees none of it until the finger lifts. |

The device cancelling a touch (a palm), or its monitor going away, cancels it in the shell. For a client,
it cancels all touches the client holds, as `wl_touch.cancel` does.

## Shell gestures

Fingers swipe as they do on a touchpad, and reach the shell as the same
`gesture_swipe_*` events, marked `direct`:

| Fingers | Swipe | Does |
| --- | --- | --- |
| 3 | horizontal | Moves to the next or previous tile |
| 3 | vertical | Moves to the next or previous workspace |
| 4 | up, down | Opens or closes the overview |

It is a swipe once the fingers travelled 24 px together, each of them going that
way (a pinch or a resting hand is not one). They must land on one monitor. The
swipe cancels them in the shell and for clients, and no client sees
the rest. It ends with the first
finger lifted. A fourth finger that lands during a three-finger swipe cancels it
and may start its own.

One or two fingers go to the client at once. A third interrupts them: from then
on its events are kept back, so it does not scroll or zoom with the swipe, which
cancels what it saw. When the fingers make no swipe, the client is sent what was
kept, in its order: after 700 ms, once they went another way (a pinch), or when
one is lifted (a tap).

There is no swipe in a locked session, a screenshot selection, a floating move
or resize a finger drives, a drag and drop, or gaming mode, where any number of
fingers belongs to the game.

The row stays under the fingers: their travel is pixels of the row, where a
touchpad's is normalized. A flick turns the page however wide it is.

### Leaving gaming mode

A finger that comes in from outside the screen, over the top or bottom edge,
leaves gaming mode: a touch that starts within 16 px of the edge and goes 100 px
in. It is known for a swipe in once it went 24 px, more inward than sideways; the
game never sees it.

Any other touch that starts there is the game's. It is given to it from its
start once it went another way, was lifted, or stayed put for 250 ms.

### The touched screen

A touch makes its screen the one the user is on, as the pointer entering it
does: swipes act there, and new windows open there.

## Pointer

The pointer is hidden from a touch until it moves, scrolls or clicks again.

## Limits

- A drag and drop an application starts by touch can only be dropped on the
  surface it started from.
- No pen and no on-screen keyboard.
