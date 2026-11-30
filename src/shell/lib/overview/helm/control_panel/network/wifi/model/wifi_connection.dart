import 'package:dbus/dbus.dart';
import 'package:nm/nm.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';

/// Why connecting to a network did not succeed, as the card names it.
enum WifiFailure {
  /// The network refused the password (or none was given).
  wrongPassword,

  /// The network went out of range.
  notFound,

  /// The system refused the request (a policy, or the probe's isolation).
  notAllowed,

  /// Connecting failed for another reason.
  failed,

  /// Disconnecting or forgetting failed for another reason.
  requestFailed,
}

/// The [WifiFailure] a device's failure [reason] stands for.
WifiFailure wifiFailureOf(NetworkManagerDeviceStateReason reason) =>
    switch (reason) {
      NetworkManagerDeviceStateReason.noSecrets ||
      NetworkManagerDeviceStateReason.supplicantDisconnect ||
      NetworkManagerDeviceStateReason.supplicantTimeout =>
        WifiFailure.wrongPassword,
      NetworkManagerDeviceStateReason.ssidNotFound => WifiFailure.notFound,
      _ => WifiFailure.failed,
    };

/// The D-Bus errors that refuse a request: the bus's own (the probe's
/// isolation answers with it too), NetworkManager's and polkit's.
const _refusals = {
  'org.freedesktop.DBus.Error.AccessDenied',
  'org.freedesktop.NetworkManager.PermissionDenied',
  'org.freedesktop.PolicyKit1.Error.NotAuthorized',
};

/// The [WifiFailure] an [error] of a request stands for: [otherwise] when
/// the request was not refused.
WifiFailure wifiFailureOfError(
  Object error, {
  WifiFailure otherwise = WifiFailure.failed,
}) =>
    error is DBusMethodResponseException && _refusals.contains(error.errorName)
    ? WifiFailure.notAllowed
    : otherwise;

/// The settings that join a network protected by [security], NetworkManager
/// filling in the rest from the access point.
///
/// Throws an [ArgumentError] for a security the card does not set up.
Map<String, Map<String, DBusValue>> joinSettings(
  WifiSecurity security,
  String? password,
) => switch (security) {
  WifiSecurity.open => const {},
  WifiSecurity.owe => const {
    '802-11-wireless-security': {'key-mgmt': DBusString('owe')},
  },
  WifiSecurity.psk || WifiSecurity.sae => {
    '802-11-wireless-security': {
      'key-mgmt': DBusString(security == WifiSecurity.sae ? 'sae' : 'wpa-psk'),
      'psk': DBusString(password ?? ''),
    },
  },
  WifiSecurity.wep || WifiSecurity.enterprise => throw ArgumentError.value(
    security,
    'security',
    'not set up by the card',
  ),
};

/// [settings] with their password replaced by [password], to save before
/// connecting again.
Map<String, Map<String, DBusValue>> withPassword(
  Map<String, Map<String, DBusValue>> settings,
  String password,
) => {
  ...settings,
  '802-11-wireless-security': {
    ...?settings['802-11-wireless-security'],
    'psk': DBusString(password),
  },
};

final _hexKey = RegExp(r'^[0-9a-fA-F]{64}$');
final _printableAscii = RegExp(r'^[\x20-\x7E]*$');

/// Whether [password] can be a key of a network protected by [security]:
/// a WPA passphrase is 8 to 63 printable ASCII characters (or the 64 hex
/// digits of the key itself); a WPA3 password only needs to be there.
bool isValidPassword(WifiSecurity security, String password) =>
    switch (security) {
      WifiSecurity.psk =>
        _hexKey.hasMatch(password) ||
            (password.length >= 8 &&
                password.length <= 63 &&
                _printableAscii.hasMatch(password)),
      WifiSecurity.sae => password.isNotEmpty,
      _ => true,
    };
