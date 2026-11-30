import 'package:dbus/dbus.dart';
import 'package:nm/nm.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_manager_state.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_access_point_list.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_devices.dart';

part 'wifi_manager.g.dart';

/// What a wireless device does: scan, connect, disconnect, forget.
@Riverpod(keepAlive: true)
class WifiManager extends _$WifiManager {
  @override
  WifiManagerState build(String address) {
    return WifiManagerState(isScanning: false);
  }

  NetworkManagerDevice get _device =>
      ref.read(nmDevicesProvider.notifier).getDevice(address)!;

  Future<NetworkManagerClient> get _client => ref.read(nmClientProvider.future);

  Future<void> scan() async {
    if (state.isScanning) return;
    final wireless = _device.wireless!;
    final listenToLastScan = wireless.propertiesChanged
        .firstWhere((properties) => properties.contains('LastScan'))
        .then((_) {
          state = state.copyWith(isScanning: false);
        });
    await wireless.requestScan();
    state = state.copyWith(isScanning: true);
    await listenToLastScan;
  }

  /// Connects to a network through its saved profile.
  Future<void> connectSaved(NmWifiNetwork network) async {
    await (await _client).activateConnection(
      device: _device,
      connection: network.savedConnection,
      accessPoint: network.bestAccessPoint,
    );
  }

  /// Joins a network not saved yet, saving a profile for it.
  Future<void> join(NmWifiNetwork network, String? password) async {
    await (await _client).addAndActivateConnection(
      connection: {
        '802-11-wireless-security': {
          'key-mgmt': const DBusString('wpa-psk'),
          'psk': DBusString(password ?? ''),
        },
      },
      device: _device,
      accessPoint: network.bestAccessPoint,
    );
  }

  /// Leaves the network the device is on, until it is connected again.
  Future<void> disconnect() => _device.disconnect();

  /// Deletes a network's saved profile (disconnecting from it).
  Future<void> forget(NmWifiNetwork network) async {
    await network.savedConnection?.delete();
  }
}
