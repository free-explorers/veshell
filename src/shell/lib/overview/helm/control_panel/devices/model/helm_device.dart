import 'package:bluez/bluez.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:upower/upower.dart';

/// A device of the Devices card: its Bluetooth side, its battery, or both.
@immutable
class HelmDevice {
  const HelmDevice({this.bluetooth, this.battery, this.isBatteryOnline = true})
    : assert(bluetooth != null || battery != null, 'no device');

  final BlueZDevice? bluetooth;

  /// `null` when the device has none, or is not connected.
  final UPowerDevice? battery;

  /// Whether [battery] is heard from: its level is the last one known
  /// otherwise.
  final bool isBatteryOnline;

  /// What it is called; may be empty.
  String get name => bluetooth?.alias ?? battery!.model;

  /// Whether it is in use. One only its battery is known of (a USB
  /// receiver's) is.
  bool get isConnected => bluetooth?.connected ?? true;

  /// Identifies it among the others.
  String get id => bluetooth?.address ?? battery!.nativePath;
}

/// The devices to show: the connected ones, then the paired ones unless
/// Bluetooth is off, each by name.
///
/// A battery goes with the Bluetooth device whose address it carries (in its
/// serial number, or its path). Some kernel drivers leave the address out:
/// the connected Bluetooth device of the same name has the battery then.
///
/// A battery that is not [isOnline] tells no level. It is left out when the
/// same device (by its serial number) is heard from another way: a mouse on
/// its cable rather than its receiver.
List<HelmDevice> groupDevices({
  required Iterable<BlueZDevice> bluetooth,
  required Iterable<UPowerDevice> batteries,
  required bool isBluetoothOn,
  bool Function(UPowerDevice battery) isOnline = _always,
}) {
  final heard = {
    for (final battery in batteries)
      if (battery.serial.isNotEmpty && isOnline(battery)) battery.serial,
  };
  final remaining = [
    for (final battery in batteries)
      if (isOnline(battery) || !heard.contains(battery.serial)) battery,
  ];
  final known = bluetooth
      .where((device) => device.connected || device.paired)
      .toList();
  final batteryOf = <BlueZDevice, UPowerDevice>{};
  for (final device in known) {
    final matching = remaining
        .where((battery) => _hasAddress(battery, device.address))
        .toList();
    if (matching.isEmpty) continue;
    batteryOf[device] = matching.first;
    // The kernel and BlueZ may both report it.
    remaining.removeWhere(matching.contains);
  }
  for (final device in known) {
    if (!device.connected || batteryOf.containsKey(device)) continue;
    final battery = remaining.firstWhereOrNull(
      (battery) =>
          battery.model.isNotEmpty &&
          battery.model.toLowerCase() == device.alias.toLowerCase(),
    );
    if (battery == null) continue;
    batteryOf[device] = battery;
    remaining.remove(battery);
  }
  return [
    for (final device in known)
      if (device.connected || isBluetoothOn)
        HelmDevice(
          bluetooth: device,
          battery: switch (batteryOf[device]) {
            final battery? when device.connected && isOnline(battery) =>
              battery,
            _ => null,
          },
        ),
    for (final battery in remaining)
      HelmDevice(battery: battery, isBatteryOnline: isOnline(battery)),
  ].sorted((a, b) {
    if (a.isConnected != b.isConnected) return a.isConnected ? -1 : 1;
    return _compareNames(a.name, b.name);
  });
}

/// The devices in range to pair with, by name. Those that tell no name yet
/// (most are not for pairing) are left out.
List<BlueZDevice> availableDevices(Iterable<BlueZDevice> devices) => devices
    .where(
      (device) => !device.paired && !device.connected && device.name.isNotEmpty,
    )
    .sorted((a, b) => _compareNames(a.alias, b.alias));

bool _always(UPowerDevice battery) => true;

int _compareNames(String a, String b) =>
    a.toLowerCase().compareTo(b.toLowerCase());

bool _hasAddress(UPowerDevice battery, String address) {
  final path = battery.nativePath.replaceAll('_', ':').toLowerCase();
  return address.isNotEmpty &&
      (battery.serial.toLowerCase() == address.toLowerCase() ||
          path.contains(address.toLowerCase()));
}
