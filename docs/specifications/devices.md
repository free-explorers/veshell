# Devices

## Description

The Helm's Devices card shows what is connected to the machine, one row per
device whatever it is attached by: a Bluetooth device and its battery are one
row, and a device on a USB receiver is a row with its battery alone. It is a
client of BlueZ and UPower on the system bus, entirely in the Dart shell
(`lib/overview/helm/control_panel/devices/` and `bluetooth/`).

The card is hidden with no device to show and no Bluetooth adapter. The
machine's own battery is not a device: it has the Battery card of the
monitoring column ([Monitoring](monitoring.md)).

## Devices and batteries

The batteries are UPower's devices, but line power and the batteries powering
the machine (`PowerSupply`). A battery belongs to the Bluetooth device whose
address it carries, in its serial number or its native path (the BlueZ object
of the device, or the kernel's `hid-<address>-battery`); a second one carrying
the same address is left out. Some kernel drivers report no address: such a
battery belongs to the connected Bluetooth device of the same name, if there
is one without a battery. Any other battery is a device of its own.

A wireless device that is off, out of range or on its cable leaves its
receiver's battery with the last level it told, which UPower goes on
reporting. The kernel tells (`online` in `/sys/class/power_supply`, read
whenever UPower refreshes the battery): such a battery shows no level, its device
keeping its row as any other; it is left out when another battery with its
serial number is heard from, as on a cable.

The rows are the connected devices, by name.

## Header

With a Bluetooth adapter, the header says when Bluetooth is off, and has two
actions:

- the Bluetooth toggle, powering every adapter: filled while on, its icon
  showing what a press does (Bluetooth off while on). A refused change leaves
  it as it was;
- Add a device, which opens the header, alone, as a card of its own on the
  paired devices and those in range. It is disabled while Bluetooth is off.

## Rows

| Row | Tap | Actions |
| --- | --- | --- |
| A Bluetooth device | disconnects | Disconnect, Forget (menu) |
| A battery alone | — | — |

While a request is under way, a spinner stands in for the row's action and the
row does nothing more. A connected device's battery trails its name: the icon of
its level (charging or not) and the percentage.

## Adding a device

The opened card searches as long as it is shown: closing it stops the
adapters' discovery. A spinner says that it is searching; a refresh button
stands in for it when it is not.

The paired devices that are not connected come first, under their own title,
each with Connect (a tap too) and Forget (menu).

Then come the devices in range that are neither connected nor paired, by name. Those that tell no name are left out: most are not for pairing, and they
show as bare addresses. Instead of rows, the list says when Bluetooth is off,
while the search has found nothing yet, and when it found nothing.

A tap pairs with the device; no other can be chosen meanwhile, and a button
cancels. A device that is paired is trusted, so that it may reconnect by
itself, then connected to. The card closes once a device is connected, and
stays open, the row saying why, when connecting failed. A pairing that failed does not
go on to connect.

## Pairing questions

The card registers a BlueZ agent (`KeyboardDisplay`) while the Helm is shown.
What it is asked opens under the device's row:

| BlueZ asks | The row shows |
| --- | --- |
| to confirm a passkey | the code, and Pair |
| to display a PIN or passkey | the code to type on the device |
| for a PIN | a field, 1 to 16 printable ASCII characters |
| for a passkey | a field, 1 to 6 digits |
| to authorize a pairing without a code | nothing: the user just asked for it |

The agent answers for the devices the user is pairing here only: any other
pairing is refused. A service is authorized for a paired device. Closing the
opened card leaves the pairing under way; closing the Helm ends it.

## Failures

A failure is named under the device's row until the next request. A pairing
the user cancelled is not one.

| Failure | Says |
| --- | --- |
| The pairing was rejected, or its code was wrong | Pairing refused |
| The device timed out, or is down | The device does not answer |
| The request was refused (`AccessDenied`, `NotPermitted`, `NotAuthorized`) | Not allowed by the system |
| Anything else while pairing or connecting | Could not connect |
| Anything else while disconnecting or forgetting | The request failed |

## Isolated instances

An instance started by the [probe](veshell_probe.md) reads the host's BlueZ
and UPower but cannot change anything: the search finds only what BlueZ knows
already, and every request says "Not allowed by the system".
