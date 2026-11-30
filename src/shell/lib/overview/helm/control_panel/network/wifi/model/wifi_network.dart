import 'dart:convert';

import 'package:nm/nm.dart';

/// How a network protects its traffic, as its access points advertise it.
enum WifiSecurity {
  /// No encryption.
  open,

  /// Opportunistic Wireless Encryption: encrypted, without a password.
  owe,

  /// The legacy WEP key: the card does not set it up.
  wep,

  /// WPA/WPA2 with a passphrase (also WPA2/WPA3 transition networks).
  psk,

  /// WPA3-only, Simultaneous Authentication of Equals, with a passphrase.
  sae,

  /// 802.1X (eduroam, corporate networks): the card does not set it up.
  enterprise;

  /// Whether joining needs a password.
  bool get needsPassword => this == psk || this == sae;

  /// Whether the card can create a connection to such a network; the others
  /// still connect through a profile made elsewhere (nmcli, nmtui).
  bool get isSupported => this != wep && this != enterprise;
}

/// The security an access point advertises in its [flags] and its WPA and
/// RSN (WPA2/WPA3) flags.
WifiSecurity wifiSecurity({
  required List<NetworkManagerWifiAccessPointFlag> flags,
  required List<NetworkManagerWifiAccessPointSecurityFlag> wpaFlags,
  required List<NetworkManagerWifiAccessPointSecurityFlag> rsnFlags,
}) {
  final keyManagement = {...wpaFlags, ...rsnFlags};
  if (keyManagement.contains(
    NetworkManagerWifiAccessPointSecurityFlag.keyManagement802_1X,
  )) {
    return WifiSecurity.enterprise;
  }
  // A WPA2/WPA3 transition network accepts a WPA2 passphrase.
  if (keyManagement.contains(
    NetworkManagerWifiAccessPointSecurityFlag.keyManagementPsk,
  )) {
    return WifiSecurity.psk;
  }
  if (keyManagement.contains(
    NetworkManagerWifiAccessPointSecurityFlag.keyManagementSae,
  )) {
    return WifiSecurity.sae;
  }
  // The open side of an OWE transition network only advertises
  // keyManagementOweTm: it is joined as an open network.
  if (keyManagement.contains(
    NetworkManagerWifiAccessPointSecurityFlag.keyManagementOwe,
  )) {
    return WifiSecurity.owe;
  }
  if (flags.contains(NetworkManagerWifiAccessPointFlag.privacy)) {
    return WifiSecurity.wep;
  }
  return WifiSecurity.open;
}

/// What the list needs to know of one access point.
typedef WifiAccessPointInfo = ({
  List<int> ssid,
  int strength,
  int frequency,
  bool isMesh,
  WifiSecurity security,
});

/// The [WifiAccessPointInfo] of a NetworkManager access point.
WifiAccessPointInfo describeAccessPoint(NetworkManagerAccessPoint point) => (
  ssid: point.ssid,
  strength: point.strength,
  frequency: point.frequency,
  isMesh: point.mode == NetworkManagerWifiMode.mesh,
  security: wifiSecurity(
    flags: point.flags,
    wpaFlags: point.wpaFlags,
    rsnFlags: point.rsnFlags,
  ),
);

/// The text of an SSID: its bytes are not guaranteed to be UTF-8.
String decodeSsid(List<int> ssid) => utf8.decode(ssid, allowMalformed: true);

/// One network in range: the access points sharing an SSID, strongest first.
///
/// [A] is the access point and [C] the saved connection: NetworkManager's in
/// the shell, plain values in tests.
class WifiNetwork<A, C> {
  const WifiNetwork({
    required this.ssid,
    required this.accessPoints,
    required this.best,
    required this.savedConnection,
    required this.isActive,
  });

  final String ssid;

  /// Never empty, the strongest first.
  final List<A> accessPoints;

  /// The strongest access point's description.
  final WifiAccessPointInfo best;

  /// The profile NetworkManager already has for this network, if any.
  final C? savedConnection;

  /// Whether the device is on (or joining) this network.
  final bool isActive;

  A get bestAccessPoint => accessPoints.first;
  WifiSecurity get security => best.security;
  int get strength => best.strength;
  bool get isSaved => savedConnection != null;
}

/// The networks in range, one per SSID: the [activeSsid] first, then the
/// saved ones, then the others, each group from the strongest signal.
///
/// Hidden networks (no SSID) and mesh points are left out, and so are saved
/// networks out of range.
List<WifiNetwork<A, C>> wifiNetworks<A, C>({
  required Iterable<A> accessPoints,
  required WifiAccessPointInfo Function(A) describe,
  required Map<String, C> savedBySsid,
  required String? activeSsid,
}) {
  final bySsid = <String, List<(A, WifiAccessPointInfo)>>{};
  for (final accessPoint in accessPoints) {
    final info = describe(accessPoint);
    if (info.isMesh || info.ssid.isEmpty) continue;
    (bySsid[decodeSsid(info.ssid)] ??= []).add((accessPoint, info));
  }
  final networks = [
    for (final MapEntry(key: ssid, value: members) in bySsid.entries)
      _network(ssid, members, savedBySsid[ssid], isActive: ssid == activeSsid),
  ];
  int rank(WifiNetwork<A, C> network) => network.isActive
      ? 0
      : network.isSaved
      ? 1
      : 2;
  return networks..sort(
    (a, b) => switch (rank(a).compareTo(rank(b))) {
      0 => switch (b.strength.compareTo(a.strength)) {
        0 => a.ssid.compareTo(b.ssid),
        final order => order,
      },
      final order => order,
    },
  );
}

WifiNetwork<A, C> _network<A, C>(
  String ssid,
  List<(A, WifiAccessPointInfo)> members,
  C? savedConnection, {
  required bool isActive,
}) {
  members.sort((a, b) => b.$2.strength.compareTo(a.$2.strength));
  return WifiNetwork(
    ssid: ssid,
    accessPoints: [for (final (accessPoint, _) in members) accessPoint],
    best: members.first.$2,
    savedConnection: savedConnection,
    isActive: isActive,
  );
}
