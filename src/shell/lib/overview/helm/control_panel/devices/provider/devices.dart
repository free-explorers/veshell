import 'package:bluez/bluez.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/devices/model/helm_device.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/battery_online.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/upower_client.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/upower_devices.dart';
import 'package:shell/shared/bluez/provider/bluez_device.dart';
import 'package:shell/shared/bluez/provider/bluez_devices.dart';
import 'package:upower/upower.dart';

part 'devices.g.dart';

/// Every device BlueZ knows of, followed as they change.
@riverpod
List<BlueZDevice> bluetoothDevices(Ref ref) => [
  for (final address
      in ref.watch(bluezDevicesProvider).value ?? const <String>{})
    ?ref.watch(bluezDeviceProvider(address)),
];

/// The devices of the Devices card: see [groupDevices].
@riverpod
List<HelmDevice> helmDevices(Ref ref) => groupDevices(
  bluetooth: ref.watch(bluetoothDevicesProvider),
  batteries: (ref.watch(upowerDevicesProvider).value ?? const <UPowerDevice>[])
      .where(
        (device) =>
            UpowerClient.getDeviceType(device) != UPowerDeviceType.linePower &&
            !UpowerClient.isSystemBattery(device),
      ),
  isOnline: (battery) =>
      ref.watch(batteryOnlineProvider(UPowerDeviceArgument(battery))),
);

/// The devices to connect to: see [pairedDevices].
@riverpod
List<BlueZDevice> pairedBluetoothDevices(Ref ref) =>
    pairedDevices(ref.watch(bluetoothDevicesProvider));

/// The devices in range to pair with: see [availableDevices].
@riverpod
List<BlueZDevice> availableBluetoothDevices(Ref ref) =>
    availableDevices(ref.watch(bluetoothDevicesProvider));
