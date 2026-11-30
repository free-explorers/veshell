import 'package:dbus/dbus.dart';
import 'package:nm/nm.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';
import 'package:shell/shared/nm/provider/nm_devices.dart';

part 'connection_per_ssid.g.dart';

/// The saved wireless profiles a device can use, by SSID.
@riverpod
class ConnectionPerSsid extends _$ConnectionPerSsid {
  @override
  Future<Map<String, NetworkManagerSettingsConnection>> build(
    String deviceAddress,
  ) async {
    final device = ref
        .read(nmDevicesProvider.notifier)
        .getDevice(deviceAddress)!;
    // Only a change of the profiles is worth reading their settings again,
    // not every property change of the device (its signal, its state).
    final subscription = device.propertiesChanged
        .where((event) => event.contains('AvailableConnections'))
        .listen((_) => ref.invalidateSelf());
    ref.onDispose(subscription.cancel);

    final connectionPerSsid = <String, NetworkManagerSettingsConnection>{};
    for (final connection in device.availableConnections) {
      final ssid = _ssid(await connection.getSettings());
      if (ssid != null) connectionPerSsid[ssid] = connection;
    }
    return connectionPerSsid;
  }
}

/// The SSID of a profile's settings, or `null` for a profile that is not a
/// wireless one or names no network.
String? _ssid(Map<String, Map<String, DBusValue>> settings) {
  final ssid = settings['802-11-wireless']?['ssid'];
  if (ssid is! DBusArray || ssid.children.isEmpty) return null;
  return decodeSsid([
    for (final byte in ssid.children)
      if (byte is DBusByte) byte.value,
  ]);
}
