# Keyboard input

## Description

Every hardware key event is intercepted before it can reach a client
(`handle_keyboard_event`, `src/embedder/keyboard/`). Smithay updates the seat's
xkb state, the compositor resolves its own hotkeys and routes the rest to
Flutter, and Flutter answers whether the shell consumed the sequence. Only
events the shell did not consume are forwarded to the focused client.

This ordering lets the shell own global shortcuts (volume, media, layout
navigation) without the client ever seeing the keys, while ordinary typing still
flows through to the client.

## Split

| Concern | Owner |
| --- | --- |
| Seat xkb state, hardware events, hotkeys the compositor owns (brightness, VT switch, `Meta+Alt+Del`, `Ctrl+Esc`) | Compositor |
| Global shell hotkeys and their resolution | Shell (Flutter) |
| Forwarding unconsumed key events to the focused client | Compositor |
| Key repetition | Client, by Wayland contract; the shell gets a compositor-side copy |

## Delivery to Flutter

Each key event reaches Flutter as two messages: the embedder `KeyData`
(`FlutterEngineSendKeyEvent`) and its legacy companion on `flutter/keyevent`
(the GTK-style raw event). The framework queues every `KeyData` and dispatches
the queue when the next companion arrives, so each `KeyData` must be followed
by its own companion before the next key's `KeyData`. The compositor sends the
companion right after the `KeyData`, as the GTK embedder does: both are posted
to the UI thread in send order. The companion's reply carries whether the shell
handled the key, which decides whether the key is forwarded to a client.

Waiting for the `KeyData` callback before sending the companion let a fast
chord (Ctrl down, A down, A up, Ctrl up in one burst, as automated input or a
busy UI thread produces) be dispatched as one queue: the keyboard state then
already showed Ctrl released when the A reached the shortcuts.

### One key in flight

Processing a key updates the seat's keyboard state at once, but the key only
reaches a client (or a shell text field, which the compositor's text input
model types into) once Flutter has answered whether the shell handled it.
Processing the next key before that answer let the two drift apart:

- a forwarded key carried the seat's modifiers at the time of the answer, so
  an instant Ctrl+A reached a client as a plain A (smithay sends the current
  modifier state with a forwarded key);
- a typed character was inserted after the framework had already applied a
  later shortcut, so a select-all was collapsed by the letter before it.

Hardware key events therefore go through a queue (`KeyQueue`): while a key
waits for Flutter's answer, the next ones wait behind it, and each is
processed — seat state, compositor hotkeys, gaming mode or Flutter — only once
the answer for the previous one has been applied. Keys that never reach
Flutter (compositor hotkeys, gaming mode) do not hold the queue. Repeats feed
the shell only and are not queued.

If Flutter does not answer within 300 ms (a stalled shell, a debugger pause),
the queue moves on rather than freeze the keyboard for clients too; the late
answer is still applied.

The cost is paid only by keys arriving faster than Flutter answers, which is
about a millisecond. Measured on a debug build, through the probe:

| Input | Before | Queued |
| --- | --- | --- |
| A lone key press, shell text field focused | 0.5 ms median | 0.5 ms median |
| A lone key press, client focused | 0.6 ms median | 0.6 ms median |
| 40 characters at once (80 events), shell text field | 3–7 ms to drain | 24–31 ms to drain |
| 40 characters at once (80 events), client | 4–5 ms to drain | 10–12 ms to drain |

Typing at human speed never queues (a key is held for tens of milliseconds).
Automated input (auto-type, remote desktop) and keys piled up behind a stalled
frame drain one answer at a time, and arrive correct.

One limit is the framework's: it finds the end of a line (`End`, and its
selecting variants) in the text as last laid out. Pressed before a typed
character had its frame, `End` stops before that character.

## Key repetition

Wayland leaves key repetition to the **client**. The compositor advertises the
user's preference through `wl_keyboard.repeat_info(rate, delay)` — `rate` in
characters per second (`0` disables repeating) and `delay` in milliseconds — and
clients (GTK, Qt, GLFW, SDL, XWayland, …) repeat held keys themselves. Mutter
and Weston follow the same rule: they never forward their own autorepeat to
Wayland clients.

Flutter is the exception: the shell is a key consumer — text fields, hotkey
handling, the overview — that does not repeat on its own. The compositor
therefore runs its own repeater (`KeyRepeater`) to feed the shell
`KeyRepeatEvent`s.

These repeats are **delivered to Flutter only**. They are never forwarded to the
focused client: doing so would double every held key, because the client is
already repeating the same key from `repeat_info`. The repeats also never mutate
the Super-shortcut forwarding state, since they are not key transitions.

The advertised values and the repeater share one source of truth:
`State::repeat_delay` (ms) and `State::repeat_rate` (characters/second). The
repeater derives its timer interval as `1000 / rate`, so the shell repeats at
the same pace clients are told to. The defaults — 500 ms delay and 30
characters/second — are within the range mainstream desktops ship (GNOME and
Windows use a 500 ms delay; KDE and X11 repeat at 25/s).

The preference is user-facing under `keyboard` in `settings.json`:

| Setting | Meaning | Default |
| --- | --- | --- |
| `repeat` | Whether holding a key repeats it at all | `true` |
| `repeatDelayMs` | Milliseconds before repetition starts | `500` |
| `repeatRate` | Repeats per second while held (`0` disables) | `30` |

Disabling `repeat` is advertised as a rate of `0`, which turns off both client
repetition (through `repeat_info`) and the shell repeater. A settings change
re-applies both through `apply_veshell_settings`.

## Layouts

The seat's keymap can carry several layouts at once. `keyboard.layout` is a
comma-separated xkb list (`us(altgr-intl),ru`); each entry may name a variant in
parentheses. The compositor compiles the whole list into a single keymap through
`XkbConfig::layout`, both at seat creation and whenever
`apply_veshell_settings` re-runs.

Switching is a shell-owned global hotkey, like the others. The shipped default
binds `system.toggleKeyboardLayout` to `Super+Space`; pressing it runs the
`ToggleKeyboardLayout` intent, which sends the `switch_keyboard_layout` platform
request. The compositor answers with `KeyboardHandle::with_xkb_state` →
`XkbContext::cycle_next_layout`, advancing the active xkb group and broadcasting
the modifier/group change to the focused client. The cycle follows the
configured order and wraps from the last layout back to the first.

The settings UI picks each entry from the catalogue the compositor reports
through `get_keyboard_layouts`, which reads libxkbregistry — the same parser
`XkbConfig` compiles against — so the picker cannot offer a layout the seat
would reject. Entries are persisted comma-separated; a hand-edited value still
deserializes, and a single-layout configuration leaves the toggle inert
(cycling always lands on the first layout).

## Global hotkeys

`keyboard.hotkeys` maps each action id to a **list** of key chords, so one action
can be reached from several keys (`Super+W` *and* `Super+Up`). The shell parses
it into `Map<String actionId, List<LogicalKeySet>>` and flattens it into the
`Shortcuts` activator map; a legacy single-string binding is read as a
one-element list, and an empty or malformed entry is skipped rather than
becoming an activator (an empty `LogicalKeySet` matches every key).

The action set is split between system/media actions and the contextual
navigation actions (`navigation.up/down/left/right`, `navigation.move*`,
`navigation.activate`, `navigation.close`). A resolved intent is dispatched from
the focused context upwards, so the same binding means different things in
different contexts; that model, its contexts and its defaults are specified in
[Navigation and actions](navigation.md).

`system.toggleOverview` adds chords that show or hide the overview, unbound by
default; a lone Super keeps doing so. Such a chord acts once per press, however
long it is held, and, as Super does, on the screen under the pointer.

`system.screenshot` and `system.recordArea`, unbound by default, do what
`Print` and `Shift+Print` do, for keyboards without that key: selecting an area
to take a screenshot of or to record. As `Print` does, either stops the
recording that runs. They act once per press. `Print` itself is the
compositor's and cannot be rebound.

`system.fillLogin` (`Super+P`) lists the password managers' accounts for the
window or the page that has the keyboard, handled by its tile (see
[Password managers](password_managers.md)).

## Super key

The shell's own gestures hang on Super: a lone tap toggles the overview,
Super + drag grabs a tile, every Super chord belongs to the shell, and the
shipped hotkeys are Super chords. `keyboard.superKey` picks the key that acts
as Super, for left-handed mouse users (a key under the right hand) and
keyboard-driven use (Caps Lock):

| Value | The chosen key | The left Super key becomes |
| --- | --- | --- |
| `leftSuper` (default) | — | Super |
| `leftAlt` | Left Alt | Alt |
| `rightAlt` | Right Alt | Right Alt (AltGr on layouts that use it) |
| `rightCtrl` | Right Ctrl | Right Ctrl |
| `capsLock` | Caps Lock | Caps Lock, as `keyboard.capsLock` makes it |
| `menu` | Menu (`KEY_COMPOSE`) | Menu |

The chosen key and the left Super key **trade places**
(`swap_super_key`, `src/embedder/keyboard/`): the swap rewrites the keycode
before Smithay's xkb state sees it, so the keymap, the shell and forwarded
clients all read the chosen key as Super, and nothing downstream knows about
the setting. Every keyboard has a left Super key, so the chosen key's own role
moves there instead of being lost: AltGr stays reachable with `rightAlt` even
on a keyboard without a right Super key. A right Super key stays Super.

- The swap is off while a game runs (gaming mode), which gets its keys as the
  device sends them.
- A swap is its own inverse: `release_all_keys` swaps the held keycodes back
  to the device's before replaying their release through the same path.
- The probe's named `super` key presses the key that currently acts as Super;
  a raw key code is the device's.
- A `settings.json` written with the former `keyboard.swapAltAndWin` switch is
  migrated at startup: `true` becomes `superKey: leftAlt`.

## XKB options

The seat keymap is compiled with one xkb option list, built from three
settings under `keyboard` by `KeyboardSettings::xkb_config`, both when the seat
is created and whenever `apply_veshell_settings` re-runs. The shell and
forwarded clients therefore share one keymap and the same remaps. These are xkb
options, not shell-side key rewrites, unlike `keyboard.superKey` (see
[Super key](#super-key), a keycode swap on the event path).

The list is the Caps Lock option, then the compose option, then
`keyboard.options`, each option once. Because it replaces
`XKB_DEFAULT_OPTIONS`, the option list is owned by the shell (same as
`keyboard.layout` overriding `XKB_DEFAULT_LAYOUT`).

### Caps Lock

`keyboard.capsLock` picks what the Caps Lock key does:

| Value | xkb option | Effect |
| --- | --- | --- |
| `default` | — | Caps Lock keeps its normal behavior |
| `control` | `ctrl:nocaps` | Caps Lock acts as an additional Control (Emacs) |
| `escape` | `caps:escape` | Caps Lock acts as Escape (Vim) |
| `swapescape` | `caps:swapescape` | Caps Lock and Escape are swapped |
| `disabled` | `caps:none` | Caps Lock is disabled |

### Compose key

`keyboard.composeKey` picks the key that starts a compose sequence
(`Multi_key`: Compose, `e`, `'` types `é`), like GNOME's "Compose Key" picker.
Each value `<key>` is the xkb option `compose:<key>`: `ralt`, `rwin`, `lwin`,
`menu`, `rctrl`, `lctrl`, `caps`, `102` (the `< >` key of ISO keyboards),
`prsc`, `sclk`, `paus` or `ins`.

The default is `none`, as on GNOME and KDE. A compose key on Right Alt would
take AltGr away from layouts that use it, the shipped `us(altgr-intl)` among
them, so the choice is the user's.

### Other options

`keyboard.options` lists any further xkb option by its xkb name
(`["grp:alt_shift_toggle"]`); a hand-edited comma-separated string is read
too. The settings UI picks each entry from the catalogue the compositor reports
through `get_keyboard_options`, which reads the option groups of
libxkbregistry, like the layout picker. The picker leaves out the options the
Caps Lock and compose key settings own, so one remap has one place to set it.
On save, only the last option picked from a single-choice group is kept.

An unknown value of `capsLock` or `composeKey` falls back to the default, and a
malformed entry of `options` is dropped, instead of failing the settings load.
An unknown but well-formed option is ignored by xkbcommon when the keymap
compiles.

### Composing in the shell

Clients compose on their own with libxkbcommon from the keysyms they receive.
The shell's text fields insert text through the embedder's text input model
instead, so it runs the same machinery (`keyboard::compose::Composer`): a key
the focused shell text field would type is first fed to an xkb compose state
loaded from the user's locale (`LC_ALL`, `LC_CTYPE`, `LANG`). Keys inside a
sequence type nothing, a completed sequence types its result, and a sequence
that matches nothing is dropped, as in GTK. Dead keys (`dead_acute`, from
`us(altgr-intl)` for instance) go through the same compose table. A change of
text field drops a sequence in progress.

## Input methods

An application that speaks `zwp_text_input_v3` (GTK 4, Qt 6) types through
the compositor: a toolkit takes the protocol as soon as a compositor offers
it, rather than reaching IBus or fcitx itself. The compositor relays it to
the input method, which connects with `zwp_input_method_v2` and types the
keys it does not compose with a `zwp_virtual_keyboard_v1` of its own
(`src/embedder/input_method.rs`); IBus (`ibus-wayland`) and fcitx5 speak
both. Without one, the compositor is the fields' input method itself, for
the password managers (see `password_managers.md`).

- Only a known input method, `ibus-wayland` or `fcitx5`, outside a Flatpak
  or snap sandbox, sees the two globals: either reads and types keys for
  any window.
- An input method grabs the keyboard, but only the keys of the field that
  took it reach it: a text field active in the window with the keyboard,
  and not a password's, in gaming mode too. Any other key goes to the
  window as if there were none: an input method may keep its grab once its
  field is gone.
- The logins the compositor types never go through it.
- The keys it lets through, from its own virtual keyboard, go straight to
  the window, around its grab; another virtual keyboard's are refused, as
  are keys with a keymap other than the seat's.
- Its candidates are a popup of its own, shown as a tooltip of the window
  below the field's cursor, and moved with it.
- Keys still reach the shell first: its hotkeys and its own fields are
  served before any input method.
- No key is logged at a level kept by default: what is typed, a password
  included, never reaches the logs.

Known limits:

- A process of the user's in a sandbox other than Flatpak or snap (bwrap,
  firejail, a container) may run under one of the two names, and be an
  input method. The user's own processes are trusted: the sandboxes that
  may not will be told apart once they speak `wp_security_context_v1`.
- The keys typed between Tab and the application telling of its password
  field, a few milliseconds, still go through the input method: holding
  every key after a Tab would slow all typing.
- A field that becomes a password's while already active is not told
  apart: smithay tells of a field's purpose only as it is enabled.

## Showing the key presses

For screencasts and presentations, the shell can show the keys pressed on
every monitor. It is off by default; `keyboard.showKeyPresses` turns it on,
from the settings or with the `system.toggleKeyPresses` hotkey (`Super+K` by
default).

`keyboard.keyPressPosition` places it in a corner or at the middle of the top
or bottom edge: `bottomRight` (the default), `bottomCenter`, `bottomLeft`,
`topRight`, `topCenter` or `topLeft`. A missing or unknown value is read as
`bottomRight`. It keeps clear of the shell's panels: 32 px past the screen
panel down the left edge and past the workspace panel along the top (and the
status bar's top panel, when shown), 32 px from the right edge and 72 px from
the bottom one. A monitor split into several screens has panels inside it too;
only the monitor's own edges are kept clear.

Every key is offered to Flutter before any client, so the shell's global
`HardwareKeyboard` sees the keys typed into clients too. `KeyPressRecorder`
adds a handler there that only watches: it always answers unhandled, so a key
goes on to the shell's shortcuts or to a client exactly as without it. The
handler exists only while an overlay watches the recorder (the setting is on);
keys that never reach Flutter (compositor hotkeys, gaming mode) are not shown.

Only the latest chord is shown (`KeyPressHistory`), never the ones before:

- a key is shown with the modifiers held, modifiers first, in the order Ctrl,
  Alt, AltGr, Shift, Super (`Ctrl + Shift + T`); typing shows each key in
  turn (`H`, `Shift + H`);
- the same chord again, pressed or repeated by holding it, counts up
  (`Backspace ×3`), until another chord replaces it;
- modifiers held before their key are shown waiting for it (`Ctrl + Shift`);
  pressed and released with no other key, they are a chord of their own (a
  lone Super, which opens the overview);
- a key held right now is lit in the accent color and sits lower, as a
  pressed key does.

Once every key is released the panel fades out after 1.6 s, and the next
press starts afresh, its count back to one.

Nothing is recorded while the session is locked, and locking drops the
history, so a password typed at the lock screen is never shown; the overlay
is also drawn below the lock screen. A password typed into a client's field
is shown like any other typing: the shell cannot tell such a field apart.

## Invariants

- Every physical key event is offered to Flutter before any client sees it.
- Key events are processed in order, one at a time through Flutter: a key is
  forwarded with the modifiers held when it was pressed.
- A client never receives a compositor-synthesized repeat; clients own their own
  repetition from `repeat_info`.
- The shell's repeats reach Flutter even while a client is focused, so shell
  text fields and hotkeys behave the same regardless of focus.
- A repeat is only emitted while its key is still physically held: a release that
  races the timer cancels the repeat rather than emitting a stray character.
- The delay and rate advertised to clients match the shell repeater's behavior.
- The shell and clients compile the same keymap, xkb options included.
- Leaving gaming mode releases every key the client believes is held and stops
  any in-flight shell repeat (`release_flutter_keys`).
