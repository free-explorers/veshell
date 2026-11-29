import 'package:collection/collection.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_manager.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/widget/bluetooth_device_list_tile.dart';
import 'package:shell/shared/bluez/provider/bluez_device.dart';
import 'package:shell/shared/bluez/provider/bluez_devices.dart';
import 'package:shell/shared/widget/expandable_card.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The Bluetooth card, or `null` without an adapter: none plugged in, or BlueZ
/// not running. Plugging an adapter in brings it back (the manager follows
/// BlueZ's adapters).
Widget? bluetoothSection(WidgetRef ref) {
  final state = ref.watch(bluetoothManagerProvider).value;
  if (state == null || !state.hasAdapter) return null;
  return const BluetoothControl();
}

class BluetoothControl extends HookConsumerWidget {
  const BluetoothControl({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bluetoothManagerState = ref.watch(bluetoothManagerProvider);
    final deviceAddresses =
        ref.watch(bluezDevicesProvider).value ?? <String>{}.lock;
    final devices = deviceAddresses
        .map((address) => ref.watch(bluezDeviceProvider(address)))
        .nonNulls
        // First connected then paired then unpaired
        .sorted((a, b) {
          if (a.connected == b.connected) {
            if (a.paired == b.paired) {
              return a.name.compareTo(b.name);
            }
            return b.paired ? 1 : -1;
          }
          return b.connected ? 1 : -1;
        })
        .toList();

    final connectedDevices = devices
        .where((device) => device.connected)
        .toList();
    return ExpandableCard(
      builder: (context, isExpanded) {
        final displayedDevices = isExpanded ? devices : connectedDevices;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  ShellIcon(
                    MdiIcons.bluetooth,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      context.l10n.bluetooth,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  Switch(
                    value: bluetoothManagerState.value?.powered ?? false,
                    onChanged: (value) {
                      if (value) {
                        ref.read(bluetoothManagerProvider.notifier).powerOn();
                      } else {
                        ref.read(bluetoothManagerProvider.notifier).powerOff();
                      }
                    },
                  ),
                ],
              ),
            ),
            Flexible(
              flex: isExpanded ? 1 : 0,
              child: ColoredBox(
                color: Colors.black12,
                child: ListView.builder(
                  shrinkWrap: true,
                  itemBuilder: (context, index) =>
                      BluetoothDeviceListTile(displayedDevices[index].address),
                  itemCount: displayedDevices.length,
                ),
              ),
            ),
            if (!isExpanded)
              TextButton(
                style: TextButton.styleFrom(
                  shape: const RoundedRectangleBorder(),
                ),
                onPressed: () {
                  ref.read(bluetoothManagerProvider.notifier).startDiscovery();
                  ExpandableCard.of(context).expand();
                },
                child: Text(context.l10n.viewMore),
              ),
          ],
        );
      },
    );
  }
}
