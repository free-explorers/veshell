import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nm/nm.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/access_point_label.dart';

WifiAccessPointInfo _point(
  String ssid, {
  int strength = 50,
  int frequency = 2412,
  bool isMesh = false,
  WifiSecurity security = WifiSecurity.psk,
}) => (
  ssid: utf8.encode(ssid),
  strength: strength,
  frequency: frequency,
  isMesh: isMesh,
  security: security,
);

List<WifiNetwork<WifiAccessPointInfo, String>> _networks(
  List<WifiAccessPointInfo> points, {
  Map<String, String> saved = const {},
  String? active,
}) => wifiNetworks(
  accessPoints: points,
  describe: (point) => point,
  savedBySsid: saved,
  activeSsid: active,
);

void main() {
  group('wifiSecurity', () {
    const psk = NetworkManagerWifiAccessPointSecurityFlag.keyManagementPsk;
    const sae = NetworkManagerWifiAccessPointSecurityFlag.keyManagementSae;
    const eap = NetworkManagerWifiAccessPointSecurityFlag.keyManagement802_1X;
    const owe = NetworkManagerWifiAccessPointSecurityFlag.keyManagementOwe;
    const oweTm = NetworkManagerWifiAccessPointSecurityFlag.keyManagementOweTm;
    const privacy = NetworkManagerWifiAccessPointFlag.privacy;

    WifiSecurity security({
      List<NetworkManagerWifiAccessPointFlag> flags = const [],
      List<NetworkManagerWifiAccessPointSecurityFlag> wpa = const [],
      List<NetworkManagerWifiAccessPointSecurityFlag> rsn = const [],
    }) => wifiSecurity(flags: flags, wpaFlags: wpa, rsnFlags: rsn);

    test('no flags is open', () {
      expect(security(), WifiSecurity.open);
    });
    test('privacy without WPA or RSN is WEP', () {
      expect(security(flags: [privacy]), WifiSecurity.wep);
    });
    test('a passphrase in WPA or RSN is PSK', () {
      expect(security(flags: [privacy], wpa: [psk]), WifiSecurity.psk);
      expect(security(flags: [privacy], rsn: [psk]), WifiSecurity.psk);
    });
    test('a WPA2/WPA3 transition network is PSK', () {
      expect(security(flags: [privacy], rsn: [psk, sae]), WifiSecurity.psk);
    });
    test('WPA3 only is SAE', () {
      expect(security(flags: [privacy], rsn: [sae]), WifiSecurity.sae);
    });
    test('802.1X is enterprise, whatever else it offers', () {
      expect(security(flags: [privacy], rsn: [eap]), WifiSecurity.enterprise);
      expect(
        security(flags: [privacy], rsn: [psk, eap]),
        WifiSecurity.enterprise,
      );
    });
    test('OWE is OWE; the open side of an OWE transition is open', () {
      expect(security(flags: [privacy], rsn: [owe]), WifiSecurity.owe);
      expect(security(rsn: [oweTm]), WifiSecurity.open);
    });
    test('PSK and SAE need a password; WEP and 802.1X are unsupported', () {
      expect(
        [
          for (final s in WifiSecurity.values)
            if (s.needsPassword) s,
        ],
        [WifiSecurity.psk, WifiSecurity.sae],
      );
      expect(
        [
          for (final s in WifiSecurity.values)
            if (!s.isSupported) s,
        ],
        [WifiSecurity.wep, WifiSecurity.enterprise],
      );
    });
  });

  group('wifiNetworks', () {
    test('groups access points by SSID, strongest first', () {
      final weak = _point('home', strength: 30);
      final strong = _point('home', strength: 80, frequency: 5180);
      final networks = _networks([weak, strong]);
      expect(networks, hasLength(1));
      expect(networks.single.ssid, 'home');
      expect(networks.single.accessPoints, [strong, weak]);
      expect(networks.single.bestAccessPoint, strong);
      expect(networks.single.best.frequency, 5180);
      expect(networks.single.strength, 80);
    });

    test('orders the active network, then saved ones, then by strength', () {
      final networks = _networks(
        [
          _point('strong', strength: 90),
          _point('saved-weak', strength: 20),
          _point('saved-strong', strength: 60),
          _point('active', strength: 10),
          _point('weak', strength: 40),
        ],
        saved: {'saved-weak': 'a', 'saved-strong': 'b', 'active': 'c'},
        active: 'active',
      );
      expect(
        [for (final network in networks) network.ssid],
        ['active', 'saved-strong', 'saved-weak', 'strong', 'weak'],
      );
      expect(networks.first.isActive, isTrue);
      expect(networks.first.savedConnection, 'c');
      expect(networks.last.isSaved, isFalse);
    });

    test('breaks strength ties by name', () {
      final networks = _networks([_point('b'), _point('a')]);
      expect([for (final network in networks) network.ssid], ['a', 'b']);
    });

    test('leaves out hidden networks, mesh points and saved networks out of '
        'range', () {
      final networks = _networks(
        [_point(''), _point('mesh', isMesh: true), _point('here')],
        saved: {'away': 'a'},
      );
      expect([for (final network in networks) network.ssid], ['here']);
    });

    test('names a network whose SSID is not UTF-8', () {
      final networks = _networks([
        (
          ssid: [0x63, 0x61, 0x66, 0xe9], // "café" in Latin-1
          strength: 50,
          frequency: 2412,
          isMesh: false,
          security: WifiSecurity.open,
        ),
      ]);
      expect(networks.single.ssid, 'caf\u{FFFD}');
    });

    test('takes the security of the strongest access point', () {
      final networks = _networks([
        _point('mixed', strength: 20, security: WifiSecurity.open),
        _point('mixed', strength: 70, security: WifiSecurity.sae),
      ]);
      expect(networks.single.security, WifiSecurity.sae);
    });
  });

  test('wifiBand names the band, not the rounded channel frequency', () {
    expect(wifiBand(2412), 2.4);
    expect(wifiBand(2462), 2.4); // 2.462 GHz would round to 2.5
    expect(wifiBand(2484), 2.4);
    expect(wifiBand(5180), 5);
    expect(wifiBand(5825), 5);
    expect(wifiBand(5955), 6);
  });
}
