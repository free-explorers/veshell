import 'package:bluez/bluez.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

/// What is being asked of a Bluetooth device.
enum BluetoothActivity { connecting, disconnecting, pairing }

/// Why a request did not succeed, as the card names it.
enum BluetoothFailure {
  /// The pairing was refused: by the device, or for a wrong code.
  pairingRefused,

  /// The device did not answer: off, or out of range.
  notAnswering,

  /// The system refused the request.
  notAllowed,

  /// Pairing or connecting failed for another reason.
  connectFailed,

  /// Disconnecting or forgetting failed.
  requestFailed,
}

/// What pairing a device asks of the user.
sealed class PairingPrompt {
  const PairingPrompt();
}

/// Does the device show [code] too?
class PairingConfirmation extends PairingPrompt {
  const PairingConfirmation(this.code);
  final String code;
}

/// Type [code] on the device (a keyboard).
class PairingCodeDisplay extends PairingPrompt {
  const PairingCodeDisplay(this.code);
  final String code;
}

/// Give the device's code: a passkey of up to 6 digits ([isPasskey]), or a
/// PIN of up to 16 characters.
class PairingCodeEntry extends PairingPrompt {
  const PairingCodeEntry({required this.isPasskey});
  final bool isPasskey;

  bool isValid(String code) => isPasskey
      ? RegExp(r'^[0-9]{1,6}$').hasMatch(code)
      : RegExp(r'^[\x20-\x7e]{1,16}$').hasMatch(code);
}

/// The last request made of a device: what is going on, or how it failed.
@immutable
class BluetoothRequest {
  const BluetoothRequest({this.activity, this.prompt, this.failure});

  final BluetoothActivity? activity;

  /// What the pairing waits for, if anything.
  final PairingPrompt? prompt;
  final BluetoothFailure? failure;

  bool get isBusy => activity != null;
}

/// Why [error] ended a request for [activity]; `null` when the user cancelled
/// it.
BluetoothFailure? bluetoothFailure(Object error, BluetoothActivity? activity) {
  switch (error) {
    case BlueZAuthenticationCanceledException():
      return null;
    case BlueZAuthenticationFailedException() ||
        BlueZAuthenticationRejectedException():
      return BluetoothFailure.pairingRefused;
    case BlueZAuthenticationTimeoutException():
      return BluetoothFailure.notAnswering;
    case BlueZNotPermittedException() || BlueZNotAuthorizedException():
      return BluetoothFailure.notAllowed;
    case DBusMethodResponseException(:final response):
      if (response.errorName == 'org.freedesktop.DBus.Error.AccessDenied') {
        return BluetoothFailure.notAllowed;
      }
      // BlueZ names the reason in the message: `br-connection-page-timeout`,
      // `Host is down`.
      final message = response.values
          .map((value) => '${value.toNative()}'.toLowerCase())
          .join(' ');
      if (response.errorName == 'org.bluez.Error.ConnectionAttemptFailed' ||
          message.contains('timeout') ||
          message.contains('host is down')) {
        return BluetoothFailure.notAnswering;
      }
  }
  return switch (activity) {
    BluetoothActivity.connecting ||
    BluetoothActivity.pairing => BluetoothFailure.connectFailed,
    BluetoothActivity.disconnecting || null => BluetoothFailure.requestFailed,
  };
}
