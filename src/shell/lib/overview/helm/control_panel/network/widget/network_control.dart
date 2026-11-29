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

/// Every network device in one card: a header with the transfer speeds of the
/// connected ones, then one row per device. A wireless row's "+" opens the
/// card on that device's networks in range.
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
        final rows = scannedDevice == null ? devices : [scannedDevice];
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  ShellIcon(
                    MdiIcons.network,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.network,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        NetworkTransferSpeed(
                          addresses: [
                            for (final (address, _) in devices) address,
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            for (final (address, type) in rows)
              if (type == NetworkManagerDeviceType.ethernet)
                EthernetDeviceRow(address)
              else
                WifiDeviceRow(
                  address,
                  isExpanded: scannedDevice != null,
                  onScan: () {
                    scanned.value = address;
                    ExpandableCard.of(context).expand();
                  },
                ),
            // The list is flexible: a direct child of the card's column, so
            // the opened card's height bounds reach it.
            if (scannedDevice != null)
              AvailableAccessPointList(address: scannedDevice.$1),
            const SizedBox(height: 8),
          ],
        );
      },
    );
  }
}
