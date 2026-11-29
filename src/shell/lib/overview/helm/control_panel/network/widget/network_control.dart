import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/ethernet/widget/ethernet_control.dart';
import 'package:shell/overview/helm/control_panel/network/widget/device_status.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/available_access_point_list.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control_icon.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/nm/provider/nm_devices.dart';
import 'package:shell/shared/widget/expandable_card.dart';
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
///    it is on and the transfer speeds, with the radio switch and "+";
///  * a single wired device: the Ethernet card, with its state, the speeds and
///    its switch;
///  * both: the Network card, its header showing the speeds of every
///    connected device, then one row per device.
///
/// "+" opens the card on that wireless device's networks in range.
class NetworkControl extends HookConsumerWidget {
  const NetworkControl(this.devices, {super.key});

  /// The devices to show, as [networkCardDevices] orders them.
  final List<(String, NetworkManagerDeviceType)> devices;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The wireless device whose networks the opened card lists.
    final scanned = useState<String?>(null);
    return ExpandableCard(
      builder: (context, isExpanded) {
        final scannedDevice = isExpanded
            ? devices.where((device) => device.$1 == scanned.value).firstOrNull
            : null;
        void scan(String address) {
          scanned.value = address;
          ExpandableCard.of(context).expand();
        }

        final Widget header;
        final List<Widget> rows;
        if (devices.length == 1) {
          final (address, type) = devices.single;
          header = type == NetworkManagerDeviceType.ethernet
              ? _CardHeader(
                  icon: const ShellIcon(MdiIcons.ethernet),
                  title: context.l10n.ethernet,
                  subtitle: _DeviceSummary(address),
                  trailing: EthernetSwitch(address),
                )
              : _CardHeader(
                  icon: WifiControlIcon(address),
                  title: context.l10n.wifi,
                  subtitle: _DeviceSummary(address),
                  trailing: WifiActions(
                    address,
                    isExpanded: scannedDevice != null,
                    onScan: () => scan(address),
                  ),
                );
          rows = const [];
        } else {
          header = _CardHeader(
            icon: const ShellIcon(MdiIcons.network),
            title: context.l10n.network,
            subtitle: NetworkTransferSpeed(
              addresses: [for (final (address, _) in devices) address],
            ),
          );
          rows = [
            for (final (address, type)
                in scannedDevice == null ? devices : [scannedDevice])
              if (type == NetworkManagerDeviceType.ethernet)
                EthernetDeviceRow(address)
              else
                WifiDeviceRow(
                  address,
                  isExpanded: scannedDevice != null,
                  onScan: () => scan(address),
                ),
            const SizedBox(height: 8),
          ];
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            ...rows,
            // The list is flexible: a direct child of the card's column, so
            // the opened card's height bounds reach it.
            if (scannedDevice != null)
              AvailableAccessPointList(address: scannedDevice.$1),
          ],
        );
      },
    );
  }
}

/// The header of the network card: an icon, a title, a one-line subtitle and
/// optional actions.
class _CardHeader extends StatelessWidget {
  const _CardHeader({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
  });

  final Widget icon;
  final String title;
  final Widget subtitle;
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
                subtitle,
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing],
        ],
      ),
    );
  }
}

/// A single device's subtitle: the network it is on (a wireless device) or
/// its state, then its transfer speeds once connected.
class _DeviceSummary extends ConsumerWidget {
  const _DeviceSummary(this.address);

  final String address;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final device = ref.watch(nmDeviceProvider(address));
    final style = Theme.of(context).textTheme.labelSmall;
    final label =
        wifiNetworkName(device) ?? deviceStateLabel(context.l10n, device.state);
    if (device.state != NetworkManagerDeviceState.activated) {
      return Text(label, style: style);
    }
    return Row(
      children: [
        Flexible(
          child: Text(
            label,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        NetworkTransferSpeed(addresses: [address]),
      ],
    );
  }
}
