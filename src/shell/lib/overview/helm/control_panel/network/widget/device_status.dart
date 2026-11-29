import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';

/// A device's connection state, as a row of the Network card names it.
String deviceStateLabel(
  AppLocalizations l10n,
  NetworkManagerDeviceState state,
) => switch (state) {
  NetworkManagerDeviceState.unknown => l10n.unknown,
  NetworkManagerDeviceState.unavailable => l10n.unavailable,
  NetworkManagerDeviceState.disconnected => l10n.disconnected,
  NetworkManagerDeviceState.prepare => l10n.prepare,
  NetworkManagerDeviceState.config => l10n.config,
  NetworkManagerDeviceState.needAuth => l10n.needAuth,
  NetworkManagerDeviceState.ipConfig => l10n.ipConfig,
  NetworkManagerDeviceState.ipCheck => l10n.ipCheck,
  NetworkManagerDeviceState.activated => l10n.connected,
  NetworkManagerDeviceState.deactivating => l10n.deactivating,
  NetworkManagerDeviceState.failed => l10n.failed,
  NetworkManagerDeviceState.unmanaged => l10n.unmanaged,
  NetworkManagerDeviceState.secondaries => l10n.secondaries,
};
