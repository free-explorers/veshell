# Audio

## Description

The Helm's Volume card sets the volume of the default output and input, and
chooses them. It is a client of the PulseAudio protocol, served by PulseAudio
or by PipeWire's `pipewire-pulse`, through the `pulseaudio` package, entirely
in the Dart shell (`lib/overview/helm/control_panel/audio/` and
`lib/shared/pulseaudio/`).

## Rows

The card has a row for the default output and one for the default input: a
mute button, a slider labelled with the device's name, and a button opening
the row, alone, as a card of its own on the devices to choose from. A tap on a
device makes it the default.

Every device of the lists has two lines: its name, cut to one line, and its
details. The default has a check before its name, and every other device the
room of one, so the names line up.

## Details

The details join, with ` · `:

| Part | From | Example |
| --- | --- | --- |
| Connection | `device.bus`, or `hdmi` in the name or profile before it (the bus of HDMI audio is the graphics card's) | `Bluetooth`, `HDMI`, `USB` |
| Format | channels and sample rate; a Bluetooth device's codec instead | `Stereo 48 kHz`, `LDAC` |
| Mode | a Bluetooth headset's, see below | `High quality` |
| Volume | the device's, `Muted` while muted | `80%` |

A part the device does not tell is left out. A reason takes the volume's
place: which applications hold a headset in headset mode, or that choosing a
headset's microphone switches it to headset mode.

The codec is `api.bluez5.codec` with PipeWire and `bluetooth.codec` with
PulseAudio, shown by its usual name (`sbc_xq` is `SBC-XQ`).

## Bluetooth modes

A Bluetooth headset plays in high quality (A2DP) without its microphone, or
in lower quality with it (HSP/HFP, headset mode): never both at once. Each
profile of its card is in one mode or neither, by its name: `a2dp-sink…` /
`a2dp_sink` is high quality; `headset-head-unit…`, `headset_head_unit` and
`handsfree_head_unit` are headset mode. PipeWire has a profile per codec of a
mode; the available one with the highest priority stands for the mode, as the
server would pick it.

In the list of outputs, a headset's output says the mode it is in, and is
followed by an entry for each other mode it can play in now. A mode that is
not available has no entry. Choosing one activates its profile and makes the
headset's new output the default, once it appears (within 5 seconds). A
headset with no output, its profile off, is offered its modes after the other
devices.

In headset mode, the details name the applications recording from the
headset's microphones: what holds it there. A paused stream and a level meter
do not count. In high quality mode, the headset's microphone in the list of
inputs says that using it switches the headset to headset mode, as PipeWire
does on its own when an application records from it.

A device belongs to a headset when it is on its card, or, naming no card,
when its name carries the headset's address (`bluez_card.14_3F_…` and
`bluez_input.14:3F:…`).

## Volume

A volume is set with one value per channel of the device: the package looks
the device up first. PulseAudio refuses a volume whose channel count is
neither one nor the device's, such as a stereo volume for a mono headset in
headset mode, where PipeWire spreads it over the channels.

## Isolated instances

An instance started by the [probe](veshell_probe.md) reads and changes the
host's audio server: its devices, volumes and Bluetooth profiles are the
host's.
