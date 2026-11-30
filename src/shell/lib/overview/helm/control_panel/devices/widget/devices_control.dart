import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_discovery.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_manager.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_requests.dart';
import 'package:shell/overview/helm/control_panel/devices/model/helm_device.dart';
import 'package:shell/overview/helm/control_panel/devices/provider/devices.dart';
import 'package:shell/overview/helm/control_panel/devices/widget/available_device_list.dart';
import 'package:shell/overview/helm/control_panel/devices/widget/device_row.dart';
import 'package:shell/overview/helm/widget/card_header.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/expandable_row.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The Devices card, or `null` with no device and no Bluetooth adapter to add
/// one with.
Widget? devicesSection(WidgetRef ref) {
  final hasAdapter =
      ref.watch(bluetoothManagerProvider).value?.hasAdapter ?? false;
  final devices = ref.watch(helmDevicesProvider);
  if (!hasAdapter && devices.isEmpty) return null;
  return DevicesControl(devices);
}

/// The devices of the machine, one row each: what it is connected to, its
/// battery, or both. With a Bluetooth adapter, the header has the Bluetooth
/// toggle and the button adding a device: it opens the header, alone, as a
/// card of its own on the devices in range.
class DevicesControl extends ConsumerWidget {
  const DevicesControl(this.devices, {super.key});

  final List<HelmDevice> devices;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasAdapter =
        ref.watch(bluetoothManagerProvider).value?.hasAdapter ?? false;
    if (hasAdapter) {
      // Keeps a pairing under way when the opened list closes.
      ref.listen(bluetoothRequestsProvider, (_, _) {});
    }
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!hasAdapter)
            HelmCardHeader(
              icon: const ShellIcon(MdiIcons.devices),
              title: context.l10n.devices,
            )
          else
            ExpandableRow(
              builder: (context, {required isExpanded}) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Header(devices, isExpanded: isExpanded),
                  // Flexible: a direct child of the opened card's column, so
                  // the screen's bounds reach it.
                  if (isExpanded) const AvailableDeviceList(),
                ],
              ),
            ),
          for (final device in devices)
            DeviceRow(device, key: ValueKey(device.id)),
          if (devices.isNotEmpty) const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header(this.devices, {required this.isExpanded});

  final List<HelmDevice> devices;
  final bool isExpanded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final isOn = ref.watch(bluetoothManagerProvider).value?.powered ?? false;
    final buttonStyle = IconButton.styleFrom(padding: const EdgeInsets.all(4));
    return HelmCardHeader(
      icon: ShellIcon(isExpanded ? MdiIcons.plus : MdiIcons.devices),
      title: isExpanded ? l10n.addDevice : l10n.devices,
      subtitle: Text(
        isOn ? _connectedSummary(l10n) : l10n.bluetoothIsOff,
        style: Theme.of(context).textTheme.labelSmall,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          // Filled while on, as the Network card's switches are.
          IconButton.filled(
            tooltip: isOn ? l10n.turnBluetoothOff : l10n.turnBluetoothOn,
            visualDensity: VisualDensity.compact,
            isSelected: isOn,
            onPressed: () => unawaited(
              ref
                  .read(bluetoothManagerProvider.notifier)
                  .setPowered(powered: !isOn),
            ),
            // What a press does, as the tooltip.
            icon: ShellIcon(isOn ? MdiIcons.bluetoothOff : MdiIcons.bluetooth),
            iconSize: 20,
            style: buttonStyle,
          ),
          if (!isExpanded)
            IconButton.filledTonal(
              tooltip: l10n.addDevice,
              visualDensity: VisualDensity.compact,
              onPressed: isOn
                  ? () => ExpandableContainer.of(context).expand()
                  : null,
              icon: const ShellIcon(MdiIcons.plus),
              iconSize: 20,
              style: buttonStyle,
            )
          else if (isSearchingDevices(ref))
            const Padding(
              padding: EdgeInsets.all(4),
              child: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(),
              ),
            )
          else
            IconButton.filledTonal(
              tooltip: l10n.scanNetworks,
              visualDensity: VisualDensity.compact,
              onPressed: isOn
                  ? () => ref.invalidate(bluetoothDiscoveryProvider)
                  : null,
              icon: const ShellIcon(MdiIcons.refresh),
              iconSize: 20,
              style: buttonStyle,
            ),
        ],
      ),
    );
  }

  /// The connected device's name, or how many there are.
  String _connectedSummary(AppLocalizations l10n) {
    final connected = devices.where((device) => device.isConnected).toList();
    return switch (connected) {
      [] => l10n.noDeviceConnected,
      [final device] when device.name.isNotEmpty => device.name,
      _ => l10n.devicesConnected(connected.length),
    };
  }
}
