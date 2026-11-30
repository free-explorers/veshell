# Network

## Description

The Helm's Network card shows the session's wired and wireless devices and
lets the user join, switch and leave Wi-Fi networks. It is a client of
NetworkManager on the system bus, entirely in the Dart shell
(`lib/overview/helm/control_panel/network/`): Veshell owns no network
service.

The card takes one of three shapes:

- a single wireless device: the Wi-Fi card, its header naming the network the
  device is on, with the radio switch and the chevron that opens it alone as
  a card of its own on the networks in range;
- a single wired device: the Ethernet card, with its state and a switch that
  connects or disconnects it;
- both: the Network card, one row per device under its title, wired devices
  first, the header offering the choice of the network output.

The card is hidden when there is no wired or wireless device. Transfer speeds
belong to the network monitoring card ([Monitoring](monitoring.md)).

## Network output

With both a wired and a wireless device, the Network card's header offers
the choice of the device carrying the traffic: a button showing the device
that carries it now (NetworkManager's primary connection), opening a menu:

- **Auto** (Wired first): every active profile leaves the choice to
  NetworkManager (route metric `-1`), which ranks devices by type, Ethernet
  (100) before Wi-Fi (600); when one drops, the other takes over;
- one entry per device, its state under it: that device's active profile
  gets route metric 50 (IPv4 and IPv6), below every default, and the other
  active profiles go back to `-1`. The others stay connected, as fallbacks.

A device without an active connection has no profile to prefer: its entry
is disabled. The choice is kept in the profiles themselves: it holds outside
the shell too, but for the current Wi-Fi network only (another network's
profile leaves the choice to NetworkManager again). The menu reads it back
from them: automatic when every active profile's metric is `-1`, else the
device with the lowest explicit metric.

Updating a profile sends its whole settings: its secrets are read
(`GetSecrets`) and sent back with them, or NetworkManager would drop them.
The device then applies its profile again (`Device.Reapply`) without
disconnecting. A refused change leaves the profiles, and the menu, as they
were.

## Device summary

A wireless device's subtitle names the network once connected, says
"Connecting to *name*…" while it joins one, and otherwise its state
(Disconnected, Unavailable, …). A wired device's subtitle is its state.

## Networks in range

The chevron opens the card on the wireless device's networks and asks for a
scan; once open, a refresh button scans again, a spinner standing in for it
while a scan runs. Both are disabled while the radio is off. NetworkManager
refuses a scan too soon after the previous one: the networks already listed
then stay, and a scan whose results never come stops waiting after 20
seconds.

The list has one row per SSID, the access points sharing it grouped under the
strongest, whose signal, band and security the row shows. It lists the
network the device is on first, then the saved networks, then the others,
each group from the strongest signal (ties by name). Hidden networks (no SSID)
and mesh points are left out, and so are saved networks out of range. An SSID
that is not UTF-8 is shown with replacement characters.

Instead of rows, the list says when the radio is off, while the first scan has
found nothing yet, and when it found nothing.

| Row | Subtitle | Tap | Actions |
| --- | --- | --- | --- |
| The network the device is on | the device's state | — | Disconnect, Forget (menu) |
| A saved network | Saved | connects through its profile | Forget (menu) |
| An open or OWE network | — | joins it | — |
| A WPA/WPA2 or WPA3 network | — | opens its password field | — |
| A WEP or 802.1X network | Set up with nmcli or nmtui | — | — |

Forget sits in a menu, away from the row's tap: it deletes the profile, and
with it the password.

## Security

The security of a network comes from its strongest access point's flags:

| Advertised | Security | Joined with |
| --- | --- | --- |
| 802.1X key management (in WPA or RSN flags) | enterprise | not set up by the card |
| PSK key management (WPA2/WPA3 transition networks too) | PSK | `key-mgmt: wpa-psk`, `psk` |
| SAE key management only (WPA3) | SAE | `key-mgmt: sae`, `psk` |
| OWE key management | OWE | `key-mgmt: owe` |
| The privacy flag alone | WEP | not set up by the card |
| Nothing (or only the open side of an OWE transition) | open | no security setting |

NetworkManager fills in the rest of a new profile from the access point. The
card stores the password in the profile, as NetworkManager does without a
secret agent; the shell runs none.

WEP and 802.1X networks are joined through a profile made elsewhere (`nmcli`,
`nmtui`, `nm-connection-editor`): once saved, such a network is listed with
the saved ones and connects on a tap like them.

## Password field

The password field opens under the network's row, empty each time, its focus
in it. It hides the password, with a button showing it. A WPA passphrase must
be 8 to 63 printable ASCII characters, or the 64 hex digits of the key
itself, the field saying so under it; a WPA3 password only needs to be there.
The Connect button, and Enter, do nothing until the password is valid.

## Connecting

While a network is being connected to, its row shows a spinner and
"Connecting…", and no other network can be chosen. The card follows the new
active connection until it is activated, the device fails, or the connection
is deactivated; it gives up after 45 seconds, deactivating the connection.
Once connected, the card closes.

A failure is named under the network's row until the next request:

| Failure | Says |
| --- | --- |
| A saved profile has no password, and none was given (`no-secrets`): NetworkManager asks a secret agent, and the shell runs none | Password needed |
| The device failed for a refused secret (`no-secrets` after a password was given, `supplicant-disconnect`, `supplicant-timeout`) | Wrong password |
| The network went out of range (`ssid-not-found`) | Network out of range |
| The request was refused (`AccessDenied`, NetworkManager's `PermissionDenied`, polkit's `NotAuthorized`) | Not allowed by the system |
| Anything else while connecting | Could not connect |
| Anything else while disconnecting or forgetting | The request failed |

A profile the card created to join a network is deleted when joining fails,
so that the network can be tried again. A wrong or missing password on a
saved WPA or WPA3 network opens its password field: the password given
replaces the profile's before connecting again, kept in the profile itself
(`psk-flags` 0) even when a secret agent owned it. A saved WEP or 802.1X profile only names
its failure.

The radio switch shows the radio's state: a refused change leaves it as it
was.

## Isolated instances

An instance started by the [probe](veshell_probe.md) reads the host's
NetworkManager but cannot change anything: scans end with the networks
already listed, and every other request says "Not allowed by the system".
