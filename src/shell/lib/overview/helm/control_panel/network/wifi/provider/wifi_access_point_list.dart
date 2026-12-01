import 'package:nm/nm.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/connection_per_ssid.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';

part 'wifi_access_point_list.g.dart';

/// A network as the shell sees it: NetworkManager's access points and
/// profile.
typedef NmWifiNetwork =
    WifiNetwork<NetworkManagerAccessPoint, NetworkManagerSettingsConnection>;

/// The networks a wireless device has in range, as [wifiNetworks] orders
/// them.
@riverpod
class WifiAccessPointList extends _$WifiAccessPointList {
  @override
  List<NmWifiNetwork> build(String address) {
    final device = ref.watch(nmDeviceProvider(address));
    final wireless = device.wireless!;
    final savedBySsid =
        ref.watch(connectionPerSsidProvider(address)).value ?? const {};

    final subscription = wireless.propertiesChanged.listen((event) {
      if (event.contains('AccessPoints')) ref.invalidateSelf();
    });
    ref.onDispose(subscription.cancel);

    final activeSsid = wireless.activeAccessPoint?.ssid;
    return wifiNetworks(
      accessPoints: wireless.accessPoints,
      describe: describeAccessPoint,
      savedBySsid: savedBySsid,
      activeSsid: activeSsid == null || activeSsid.isEmpty
          ? null
          : decodeSsid(activeSsid),
    );
  }
}
