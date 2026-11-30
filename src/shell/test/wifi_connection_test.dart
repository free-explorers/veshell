import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nm/nm.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_connection.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';

DBusMethodErrorResponse _error(String name) => DBusMethodErrorResponse(name);

void main() {
  group('joinSettings', () {
    test('an open network needs nothing', () {
      expect(joinSettings(WifiSecurity.open, null), isEmpty);
    });

    test('OWE names its key management only', () {
      expect(joinSettings(WifiSecurity.owe, null), {
        '802-11-wireless-security': {'key-mgmt': const DBusString('owe')},
      });
    });

    test('PSK and SAE carry the password', () {
      expect(joinSettings(WifiSecurity.psk, 'secret12'), {
        '802-11-wireless-security': {
          'key-mgmt': const DBusString('wpa-psk'),
          'psk': const DBusString('secret12'),
        },
      });
      expect(
        joinSettings(
          WifiSecurity.sae,
          'pw',
        )['802-11-wireless-security']!['key-mgmt'],
        const DBusString('sae'),
      );
    });

    test('WEP and 802.1X are not set up', () {
      expect(() => joinSettings(WifiSecurity.wep, 'key'), throwsArgumentError);
      expect(
        () => joinSettings(WifiSecurity.enterprise, null),
        throwsArgumentError,
      );
    });
  });

  test('withPassword replaces the password and keeps the rest', () {
    final settings = {
      'connection': {'id': const DBusString('home')},
      '802-11-wireless-security': {'key-mgmt': const DBusString('wpa-psk')},
    };
    expect(withPassword(settings, 'new-pass'), {
      'connection': {'id': const DBusString('home')},
      '802-11-wireless-security': {
        'key-mgmt': const DBusString('wpa-psk'),
        'psk': const DBusString('new-pass'),
        'psk-flags': const DBusUint32(0),
      },
    });
  });

  group('failures', () {
    test('a secret refused is a wrong password', () {
      for (final reason in [
        NetworkManagerDeviceStateReason.noSecrets,
        NetworkManagerDeviceStateReason.supplicantDisconnect,
        NetworkManagerDeviceStateReason.supplicantTimeout,
      ]) {
        expect(
          wifiFailureOf(reason, sentPassword: true),
          WifiFailure.wrongPassword,
        );
      }
      expect(
        wifiFailureOf(
          NetworkManagerDeviceStateReason.supplicantDisconnect,
          sentPassword: false,
        ),
        WifiFailure.wrongPassword,
      );
    });

    test('a secret missing, none given, is a password needed', () {
      // A saved profile without its password: no agent provides it.
      expect(
        wifiFailureOf(
          NetworkManagerDeviceStateReason.noSecrets,
          sentPassword: false,
        ),
        WifiFailure.passwordNeeded,
      );
    });

    test('a network gone is out of range; anything else failed', () {
      expect(
        wifiFailureOf(
          NetworkManagerDeviceStateReason.ssidNotFound,
          sentPassword: false,
        ),
        WifiFailure.notFound,
      );
      expect(
        wifiFailureOf(
          NetworkManagerDeviceStateReason.dhcpFailed,
          sentPassword: false,
        ),
        WifiFailure.failed,
      );
    });

    test('denied requests are not allowed; other errors failed', () {
      expect(
        wifiFailureOfError(
          DBusAccessDeniedException(
            _error('org.freedesktop.DBus.Error.AccessDenied'),
          ),
        ),
        WifiFailure.notAllowed,
      );
      expect(
        wifiFailureOfError(
          DBusMethodResponseException(
            _error('org.freedesktop.NetworkManager.PermissionDenied'),
          ),
        ),
        WifiFailure.notAllowed,
      );
      expect(
        wifiFailureOfError(
          DBusMethodResponseException(
            _error('org.freedesktop.NetworkManager.UnknownConnection'),
          ),
        ),
        WifiFailure.failed,
      );
      expect(
        wifiFailureOfError(
          DBusMethodResponseException(
            DBusMethodErrorResponse.accessDenied('isolated'),
          ),
        ),
        WifiFailure.notAllowed,
        reason: 'as the probe refuses a call',
      );
      expect(wifiFailureOfError(StateError('gone')), WifiFailure.failed);
      expect(
        wifiFailureOfError(
          StateError('gone'),
          otherwise: WifiFailure.requestFailed,
        ),
        WifiFailure.requestFailed,
      );
    });
  });

  group('isValidPassword', () {
    test('a WPA passphrase is 8 to 63 printable ASCII characters', () {
      expect(isValidPassword(WifiSecurity.psk, '1234567'), isFalse);
      expect(isValidPassword(WifiSecurity.psk, '12345678'), isTrue);
      expect(isValidPassword(WifiSecurity.psk, 'a' * 63), isTrue);
      expect(isValidPassword(WifiSecurity.psk, 'x' * 64), isFalse);
      expect(isValidPassword(WifiSecurity.psk, 'motdepassé'), isFalse);
    });

    test('or the 64 hex digits of the key', () {
      expect(isValidPassword(WifiSecurity.psk, 'aB' * 32), isTrue);
    });

    test('a WPA3 password only needs to be there', () {
      expect(isValidPassword(WifiSecurity.sae, ''), isFalse);
      expect(isValidPassword(WifiSecurity.sae, 'é'), isTrue);
    });
  });
}
