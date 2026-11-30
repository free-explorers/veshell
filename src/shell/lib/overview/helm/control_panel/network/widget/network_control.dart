import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/ethernet/widget/ethernet_control.dart';
import 'package:shell/overview/helm/control_panel/network/widget/network_output_menu.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/available_access_point_list.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control_icon.dart';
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
  return NetworkControl(devices);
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
          ? _CardHeader(
              icon: const ShellIcon(MdiIcons.ethernet),
              title: context.l10n.ethernet,
              subtitle: _DeviceSummary(address),
              trailing: EthernetSwitch(address),
            )
          : WifiExpandableRow(
              address,
              row: (context, {required isExpanded, required onOpen}) =>
                  _CardHeader(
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
          _CardHeader(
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
class WifiExpandableRow extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return ExpandableRow(
      builder: (context, {required isExpanded}) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row(
            context,
            isExpanded: isExpanded,
            onOpen: () => ExpandableContainer.of(context).expand(),
          ),
          // Flexible: a direct child of the opened card's column, so the
          // screen's bounds reach it.
          if (isExpanded) AvailableAccessPointList(address: address),
        ],
      ),
    );
  }
}

/// The header of the network card: an icon, a title, an optional one-line
/// subtitle and optional actions.
class _CardHeader extends StatelessWidget {
  const _CardHeader({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final Widget icon;
  final String title;
  final Widget? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final trailing = this.trailing;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IconTheme.merge(
            data: IconThemeData(color: Theme.of(context).colorScheme.primary),
            child: icon,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleLarge),
                ?subtitle,
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing],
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
