import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

/// Why a request did not succeed, as the card names it.
enum VolumeFailure {
  /// An application has files open on it.
  busy,

  /// The system refused the request.
  notAllowed,
  failed,
}

/// The last request made of a volume: going on, or how it failed.
@immutable
class VolumeRequest {
  const VolumeRequest({this.failure});

  /// `null` while it goes on.
  final VolumeFailure? failure;

  bool get isBusy => failure == null;
}

/// Why [error] ended a request; `null` when the user dismissed the
/// authorization it asked for.
VolumeFailure? volumeFailure(Object error) {
  if (error is! DBusMethodResponseException) return VolumeFailure.failed;
  final name = error.response.errorName;
  if (name.endsWith('NotAuthorizedDismissed')) return null;
  if (name.endsWith('DeviceBusy')) return VolumeFailure.busy;
  if (name.contains('NotAuthorized') || name.endsWith('AccessDenied')) {
    return VolumeFailure.notAllowed;
  }
  return VolumeFailure.failed;
}
