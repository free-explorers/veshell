import 'dart:convert';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/widget/device_status.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_manager.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control_icon.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// A wireless device's row of the Network card: its connection state and the
/// network it is on, the radio switch, and "+" to open the card on the
/// networks in range ([isExpanded]: refresh them instead).
class WifiDeviceRow extends ConsumerWidget {
  const WifiDeviceRow(
    this.address, {
    required this.isExpanded,
    required this.onScan,
    super.key,
  });
  final String address;
  final bool isExpanded;

  /// Opens the card on this device's networks in range.
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final device = ref.watch(nmDeviceProvider(address));
    final state = deviceStateLabel(context.l10n, device.state);
    final network = wifiNetworkName(device);
    return ListTile(
      leading: WifiControlIcon(address),
      title: Text(context.l10n.wifi),
      subtitle: Text(
        network == null
            ? state
            : context.l10n.networkStateWithName(state, network),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: WifiActions(address, isExpanded: isExpanded, onScan: onScan),
    );
  }
}

/// The name of the network a wireless device is connected to, or `null`
/// when it is not connected.
String? wifiNetworkName(NetworkManagerDevice device) {
  if (device.state != NetworkManagerDeviceState.activated) return null;
  final ssid = device.wireless?.activeAccessPoint?.ssid;
  if (ssid == null || ssid.isEmpty) return null;
  return utf8.decode(ssid, allowMalformed: true);
}

/// A wireless device's actions: the radio switch, and "+" to open the card on
/// the networks in range ([isExpanded]: refresh them instead).
class WifiActions extends ConsumerWidget {
  const WifiActions(
    this.address, {
    required this.isExpanded,
    required this.onScan,
    super.key,
  });
  final String address;
  final bool isExpanded;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(nmClientProvider).value;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        Switch(
          value: client?.wirelessEnabled ?? false,
          onChanged: client == null
              ? null
              : (value) => client.setWirelessEnabled(value),
        ),
        if (!isExpanded)
          IconButton.filledTonal(
            tooltip: context.l10n.wifiNetworks,
            visualDensity: VisualDensity.compact,
            onPressed: () {
              onScan();
              ref.read(wifiManagerProvider(address).notifier).scan();
            },
            icon: const ShellIcon(MdiIcons.plus),
            iconSize: 20,
            style: IconButton.styleFrom(padding: const EdgeInsets.all(4)),
          )
        else if (ref.watch(wifiManagerProvider(address)).isScanning)
          const Padding(
            padding: EdgeInsets.all(4),
            child: SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(),
            ),
          )
        else
          IconButton.filledTonal(
            visualDensity: VisualDensity.compact,
            onPressed: () =>
                ref.read(wifiManagerProvider(address).notifier).scan(),
            icon: const ShellIcon(MdiIcons.refresh),
            iconSize: 20,
            style: IconButton.styleFrom(padding: const EdgeInsets.all(4)),
          ),
      ],
    );
  }
}
