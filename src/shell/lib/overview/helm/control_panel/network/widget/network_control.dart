import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/ethernet/widget/ethernet_control.dart';
import 'package:shell/overview/helm/control_panel/network/widget/network_output_menu.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_manager.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/available_access_point_list.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control_icon.dart';
import 'package:shell/overview/helm/widget/card_header.dart';
import 'package:shell/overview/helm/widget/helm_card_anchor.dart';
import 'package:shell/overview/model/helm_card.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/nm/provider/nm_devices.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/expandable_row.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The Network card, or `null` when there is no wired or wireless device.
Widget? networkSection(WidgetRef ref) {
  final addresses = ref.watch(nmDevicesProvider).value;
  if (addresses == null) return null;
  final devices = networkCardDevices([
    for (final address in addresses)
      (address, ref.read(nmDeviceProvider(address)).deviceType),
  ]);
  if (devices.isEmpty) return null;
  return HelmCardAnchor(card: HelmCard.network, child: NetworkControl(devices));
}

/// The devices the Network card shows, wired ones first.
List<(String, NetworkManagerDeviceType)> networkCardDevices(
  Iterable<(String, NetworkManagerDeviceType)> devices,
) => [
  for (final type in const [
    NetworkManagerDeviceType.ethernet,
    NetworkManagerDeviceType.wifi,
  ])
    ...devices.where((device) => device.$2 == type),
];

/// The network card, in one of three shapes:
///  * a single wireless device: the Wi-Fi card, its header showing the network
///    it is on, with the radio switch and the chevron;
///  * a single wired device: the Ethernet card, with its state and its switch;
///  * both: the Network card, one row per device under its title, which
///    offers the choice of the device carrying the traffic
///    ([NetworkOutputMenu]).
///
/// The transfer speeds are the network monitoring card's.
///
/// The chevron opens a wireless device's row, alone, as a card of its own
/// listing the networks in range ([WifiExpandableRow]); the rest of the card
/// stays where it is.
class NetworkControl extends StatelessWidget {
  const NetworkControl(this.devices, {super.key});

  /// The devices to show, as [networkCardDevices] orders them.
  final List<(String, NetworkManagerDeviceType)> devices;

  @override
  Widget build(BuildContext context) {
    final Widget content;
    if (devices.length == 1) {
      final (address, type) = devices.single;
      content = type == NetworkManagerDeviceType.ethernet
          ? HelmCardHeader(
              icon: const ShellIcon(MdiIcons.ethernet),
              title: context.l10n.ethernet,
              subtitle: _DeviceSummary(address),
              trailing: EthernetSwitch(address),
            )
          : WifiExpandableRow(
              address,
              row: (context, {required isExpanded, required onOpen}) =>
                  HelmCardHeader(
                    icon: WifiControlIcon(address),
                    title: context.l10n.wifi,
                    subtitle: _DeviceSummary(address),
                    trailing: WifiActions(
                      address,
                      isExpanded: isExpanded,
                      onScan: onOpen,
                    ),
                  ),
            );
    } else {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HelmCardHeader(
            icon: const ShellIcon(MdiIcons.network),
            title: context.l10n.network,
            trailing: NetworkOutputMenu(devices),
          ),
          for (final (address, type) in devices)
            if (type == NetworkManagerDeviceType.ethernet)
              EthernetDeviceRow(address)
            else
              WifiExpandableRow(
                address,
                row: (context, {required isExpanded, required onOpen}) =>
                    WifiDeviceRow(
                      address,
                      isExpanded: isExpanded,
                      onScan: onOpen,
                    ),
              ),
          const SizedBox(height: 8),
        ],
      );
    }
    return Card(clipBehavior: Clip.antiAlias, child: content);
  }
}

/// A wireless device's [row], opening alone as a card of its own over it,
/// the device's networks in range under it.
class WifiExpandableRow extends ConsumerWidget {
  const WifiExpandableRow(this.address, {required this.row, super.key});

  final String address;

  /// The row, open or not; its `onOpen` opens it.
  final Widget Function(
    BuildContext context, {
    required bool isExpanded,
    required VoidCallback onOpen,
  })
  row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ExpandableRow(
      builder: (context, {required isExpanded}) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HelmCardAnchor(
            card: HelmCard.wifi,
            // With the radio off, there is nothing to list.
            onReveal: () {
              if (!context.mounted) return false;
              final client = ref.read(nmClientProvider).value;
              if (!(client?.wirelessEnabled ?? false)) return false;
              ExpandableContainer.of(context).expand();
              unawaited(ref.read(wifiManagerProvider(address).notifier).scan());
              return true;
            },
            child: row(
              context,
              isExpanded: isExpanded,
              onOpen: () => ExpandableContainer.of(context).expand(),
            ),
          ),
          // Flexible: a direct child of the opened card's column, so the
          // screen's bounds reach it.
          if (isExpanded) AvailableAccessPointList(address: address),
        ],
      ),
    );
  }
}

/// A single device's subtitle: see [deviceSummary].
class _DeviceSummary extends ConsumerWidget {
  const _DeviceSummary(this.address);

  final String address;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final device = ref.watch(nmDeviceProvider(address));
    return Text(
      deviceSummary(context.l10n, device),
      style: Theme.of(context).textTheme.labelSmall,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
