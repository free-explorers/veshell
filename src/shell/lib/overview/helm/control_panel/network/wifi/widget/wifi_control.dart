import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/widget/device_status.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_manager.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control_icon.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// A wireless device's row of the Network card: what it is on, the radio
/// switch, and the chevron that opens the card on the networks in range
/// ([isExpanded]: a button refreshing them instead).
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
    return ListTile(
      leading: WifiControlIcon(address),
      title: Text(context.l10n.wifi),
      subtitle: Text(
        deviceSummary(context.l10n, device),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: WifiActions(address, isExpanded: isExpanded, onScan: onScan),
    );
  }
}

/// The states of a device that is joining a network.
const Set<NetworkManagerDeviceState> activatingDeviceStates = {
  NetworkManagerDeviceState.prepare,
  NetworkManagerDeviceState.config,
  NetworkManagerDeviceState.needAuth,
  NetworkManagerDeviceState.ipConfig,
  NetworkManagerDeviceState.ipCheck,
  NetworkManagerDeviceState.secondaries,
};

/// What a network device is on, in one line: a wireless device's network
/// once connected, "Connecting to …" while it joins one; its state
/// otherwise.
String deviceSummary(AppLocalizations l10n, NetworkManagerDevice device) {
  final ssid = device.wireless?.activeAccessPoint?.ssid;
  if (ssid != null && ssid.isNotEmpty) {
    if (device.state == NetworkManagerDeviceState.activated) {
      return decodeSsid(ssid);
    }
    if (activatingDeviceStates.contains(device.state)) {
      return l10n.connectingTo(decodeSsid(ssid));
    }
  }
  return deviceStateLabel(l10n, device.state);
}

/// A wireless device's actions: the radio switch, and the chevron that opens
/// the card on the networks in range ([isExpanded]: a button refreshing
/// them instead). With the radio off, there is nothing to list.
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
    final isRadioOn = client?.wirelessEnabled ?? false;
    final manager = ref.read(wifiManagerProvider(address).notifier);
    final buttonStyle = IconButton.styleFrom(padding: const EdgeInsets.all(4));
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        Switch(
          value: isRadioOn,
          // A refused change leaves the switch showing the radio's state.
          onChanged: client == null
              ? null
              : (value) => unawaited(
                  client.setWirelessEnabled(value).catchError((_) {}),
                ),
        ),
        if (!isExpanded)
          IconButton.filledTonal(
            tooltip: context.l10n.wifiNetworks,
            visualDensity: VisualDensity.compact,
            onPressed: isRadioOn
                ? () {
                    onScan();
                    unawaited(manager.scan());
                  }
                : null,
            icon: const ShellIcon(MdiIcons.chevronDown),
            iconSize: 20,
            style: buttonStyle,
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
            tooltip: context.l10n.scanNetworks,
            visualDensity: VisualDensity.compact,
            onPressed: isRadioOn ? () => unawaited(manager.scan()) : null,
            icon: const ShellIcon(MdiIcons.refresh),
            iconSize: 20,
            style: buttonStyle,
          ),
      ],
    );
  }
}
