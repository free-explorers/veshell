import 'package:flutter/foundation.dart' show immutable;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/sampling/proc_files.dart';
import 'package:upower/upower.dart';

part 'battery_online.g.dart';

/// Whether the kernel hears the device whose battery is [nativePath], a power
/// supply's name. One that does not say (it is not the kernel's, or its
/// driver has no such attribute) is taken to be heard.
///
/// A wireless device that is turned off, out of range or on its cable leaves
/// its receiver's battery with the last level it told. UPower goes on
/// reporting that level as if it were current, and drops this attribute.
bool isPowerSupplyOnline(
  String nativePath, {
  String root = '/sys/class/power_supply',
}) {
  final name = nativePath.split('/').last;
  if (name.isEmpty) return true;
  return readTextFileSync('$root/$name/online')?.trim() != '0';
}

/// A [UPowerDevice] as a provider argument, the same device being the same
/// argument.
///
/// Riverpod's debug tools print the arguments of the providers they track,
/// and a device's own `toString` throws for a type the upower package does
/// not know, such as a Bluetooth headset's (17).
@immutable
final class UPowerDeviceArgument {
  const UPowerDeviceArgument(this.device);

  final UPowerDevice device;

  @override
  bool operator ==(Object other) =>
      other is UPowerDeviceArgument && identical(other.device, device);

  @override
  int get hashCode => identityHashCode(device);

  @override
  String toString() {
    try {
      return 'UPowerDevice(${device.nativePath})';
    } on Object catch (_) {
      return 'UPowerDevice#${identityHashCode(device)}';
    }
  }
}

/// [isPowerSupplyOnline] of the device, read again whenever UPower refreshes
/// it.
@riverpod
bool batteryOnline(Ref ref, UPowerDeviceArgument argument) {
  final device = argument.device;
  final subscription = device.propertiesChanged.listen(
    (_) => ref.invalidateSelf(),
  );
  ref.onDispose(subscription.cancel);
  return isPowerSupplyOnline(device.nativePath);
}
