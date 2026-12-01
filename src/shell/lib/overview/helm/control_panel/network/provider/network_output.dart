import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:nm/nm.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/network/model/network_output.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/nm/provider/nm_devices.dart';
import 'package:shell/shared/provider/dbus_client.dart';

part 'network_output.g.dart';

/// The route metric of each wired or wireless device's active profile, and
/// the device carrying the traffic now (`primary`, by address).
typedef NetworkOutputState = ({
  Map<String, int> metricByDevice,
  String? primary,
});

const _networkManager = 'org.freedesktop.NetworkManager';

/// Which device carries the traffic: read from, and written to, the route
/// metrics of the devices' active profiles (see [outputChanges]).
@riverpod
class NetworkOutput extends _$NetworkOutput {
  @override
  Future<NetworkOutputState> build() async {
    final client = await ref.watch(nmClientProvider.future);
    final subscription = client.propertiesChanged
        .where((names) => names.contains('PrimaryConnection'))
        .listen((_) => ref.invalidateSelf());
    ref.onDispose(subscription.cancel);

    final metricByDevice = <String, int>{};
    for (final address in await ref.watch(nmDevicesProvider.future)) {
      // A device's changes (its active connection among them) read again.
      final device = ref.watch(nmDeviceProvider(address));
      if (device.deviceType != NetworkManagerDeviceType.ethernet &&
          device.deviceType != NetworkManagerDeviceType.wifi) {
        continue;
      }
      final profile = device.activeConnection?.connection;
      if (profile == null) continue;
      metricByDevice[address] = routeMetricOf(await profile.getSettings());
    }
    return (
      metricByDevice: metricByDevice,
      primary: client.primaryConnection?.devices.firstOrNull?.hwAddress,
    );
  }

  /// Makes [choice] (a device's address, or `null` for automatic) carry the
  /// traffic: its active profile's route metric is saved and reapplied to
  /// the device, without disconnecting it; the other active profiles are
  /// left to NetworkManager again.
  ///
  /// A refused change leaves the profiles as they were: the menu reads them
  /// again either way.
  Future<void> choose(String? choice) async {
    final current = state.value;
    if (current == null) return;
    try {
      for (final MapEntry(key: address, value: metric) in outputChanges(
        current.metricByDevice,
        choice,
      ).entries) {
        final device = ref.read(nmDevicesProvider.notifier).getDevice(address);
        final profile = device?.activeConnection?.connection;
        if (device == null || profile == null) continue;
        var settings = await profile.getSettings();
        for (final name in secretSettings) {
          if (!settings.containsKey(name)) continue;
          settings = withSecrets(
            settings,
            await profile
                .getSecrets(name)
                .catchError((_) => <String, Map<String, DBusValue>>{}),
          );
        }
        await profile.update(withRouteMetric(settings, metric));
        await _reapply(device);
      }
    } on Object catch (error) {
      debugPrint('Network output not changed: $error');
    } finally {
      ref.invalidateSelf();
    }
  }

  /// Applies [device]'s active profile again, as saved, without
  /// disconnecting it. NetworkManager's client library leaves the device's
  /// object path out: it is found by its interface.
  Future<void> _reapply(NetworkManagerDevice device) async {
    final bus = ref.read(dbusClientProvider);
    final interface = device.ipInterface.isNotEmpty
        ? device.ipInterface
        : device.interface;
    final found =
        await DBusRemoteObject(
          bus,
          name: _networkManager,
          path: DBusObjectPath('/org/freedesktop/NetworkManager'),
        ).callMethod(_networkManager, 'GetDeviceByIpIface', [
          DBusString(interface),
        ], replySignature: DBusSignature('o'));
    await DBusRemoteObject(
      bus,
      name: _networkManager,
      path: found.returnValues.first as DBusObjectPath,
    ).callMethod('$_networkManager.Device', 'Reapply', [
      // No settings: the profile's own, as just saved.
      DBusDict(DBusSignature('s'), DBusSignature('a{sv}')),
      const DBusUint64(0),
      const DBusUint32(0),
    ], replySignature: DBusSignature(''));
  }
}
