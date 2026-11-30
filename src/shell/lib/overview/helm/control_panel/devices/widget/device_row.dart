import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/model/bluetooth_request.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_requests.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/widget/bluetooth_device_icon.dart';
import 'package:shell/overview/helm/control_panel/devices/model/helm_device.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/upower_client.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/widget/battery_bar.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:upower/upower.dart';

/// A device of the Devices card: its name, its battery, and, for a Bluetooth
/// one, connecting and disconnecting (the row's tap too) and Forget, in a
/// menu away from it. One that is not connected is dimmed.
class DeviceRow extends ConsumerWidget {
  const DeviceRow(this.device, {super.key});

  final HelmDevice device;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final bluetooth = device.bluetooth;
    final battery = device.battery;
    final request = bluetooth == null
        ? null
        : ref.watch(
            bluetoothRequestsProvider.select(
              (requests) => requests[bluetooth.address],
            ),
          );
    final requests = ref.read(bluetoothRequestsProvider.notifier);
    final isBusy = request?.isBusy ?? false;
    final color = device.isConnected
        ? null
        : theme.colorScheme.onSurfaceVariant;
    // A device that connected by itself since did not fail.
    final failure = device.isConnected && !_failedConnected(request)
        ? null
        : request?.failure;

    void toggle() => unawaited(
      device.isConnected
          ? requests.disconnect(bluetooth!)
          : requests.connect(bluetooth!),
    );

    return InkWell(
      onTap: bluetooth == null || isBusy ? null : toggle,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 4),
        child: Row(
          spacing: 16,
          children: [
            IconTheme.merge(
              data: IconThemeData(color: color),
              child: _icon(),
            ),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 32),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            device.name.isEmpty ? l10n.unknown : device.name,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: color,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (battery != null) ...[
                          const SizedBox(width: 8),
                          BatteryPercentage(battery),
                        ],
                        if (bluetooth != null) ...[
                          const SizedBox(width: 8),
                          if (isBusy)
                            const Padding(
                              padding: EdgeInsets.all(4),
                              child: SizedBox.square(
                                dimension: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 3,
                                ),
                              ),
                            )
                          else
                            IconButton(
                              tooltip: device.isConnected
                                  ? l10n.disconnectNetwork
                                  : l10n.connectNetwork,
                              visualDensity: VisualDensity.compact,
                              onPressed: toggle,
                              iconSize: 20,
                              icon: ShellIcon(
                                device.isConnected
                                    ? MdiIcons.linkVariantOff
                                    : MdiIcons.bluetoothConnect,
                              ),
                            ),
                          PopupMenuButton<void>(
                            style: const ButtonStyle(
                              visualDensity: VisualDensity.compact,
                            ),
                            iconSize: 20,
                            enabled: !isBusy,
                            icon: const ShellIcon(MdiIcons.dotsVertical),
                            itemBuilder: (context) => [
                              PopupMenuItem(
                                onTap: () =>
                                    unawaited(requests.forget(bluetooth)),
                                child: Text(l10n.forgetNetwork),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (battery != null) BatteryBar(battery),
                  if (failure != null)
                    Text(
                      bluetoothFailureLabel(l10n, failure),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Whether what failed was asked of the device while connected.
  static bool _failedConnected(BluetoothRequest? request) =>
      request?.failure == BluetoothFailure.requestFailed ||
      request?.failure == BluetoothFailure.notAllowed;

  Widget _icon() {
    final icon = device.bluetooth?.icon ?? '';
    final battery = device.battery;
    return icon.isEmpty && battery != null
        ? ShellIcon(_batteryDeviceIcon(battery))
        : BluetoothDeviceIcon(icon);
  }
}

IconData _batteryDeviceIcon(UPowerDevice device) =>
    switch (UpowerClient.getDeviceType(device)) {
      UPowerDeviceType.unknown ||
      UPowerDeviceType.linePower ||
      UPowerDeviceType.battery ||
      UPowerDeviceType.ups => MdiIcons.battery,
      UPowerDeviceType.monitor => MdiIcons.monitor,
      UPowerDeviceType.mouse => MdiIcons.mouse,
      UPowerDeviceType.keyboard => MdiIcons.keyboard,
      UPowerDeviceType.pda => MdiIcons.tablet,
      UPowerDeviceType.phone => MdiIcons.cellphone,
    };

/// What the card says of a [failure].
String bluetoothFailureLabel(AppLocalizations l10n, BluetoothFailure failure) =>
    switch (failure) {
      BluetoothFailure.pairingRefused => l10n.pairingRefused,
      BluetoothFailure.notAnswering => l10n.deviceNotAnswering,
      BluetoothFailure.notAllowed => l10n.wifiNotAllowed,
      BluetoothFailure.connectFailed => l10n.wifiConnectFailed,
      BluetoothFailure.requestFailed => l10n.wifiRequestFailed,
    };
