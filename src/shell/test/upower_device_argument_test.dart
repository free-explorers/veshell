import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/battery_online.dart';
import 'package:upower/upower.dart';

void main() {
  // A device whose properties are not loaded: its own getters throw, as its
  // type does for a Bluetooth headset (17), which upower does not know.
  final bus = DBusClient(DBusAddress('unix:path=/nonexistent'));
  tearDownAll(bus.close);
  UPowerDevice device() => UPowerDevice(
    bus,
    DBusObjectPath('/org/freedesktop/UPower/devices/headset_dev_00'),
  );

  test('prints without reading the device', () {
    final headset = device();
    expect(headset.toString, throwsA(anything));
    expect(
      UPowerDeviceArgument(headset).toString(),
      startsWith('UPowerDevice'),
    );
  });

  test('is the same argument for the same device only', () {
    final headset = device();
    expect(UPowerDeviceArgument(headset), UPowerDeviceArgument(headset));
    expect(
      UPowerDeviceArgument(headset).hashCode,
      UPowerDeviceArgument(headset).hashCode,
    );
    expect(
      UPowerDeviceArgument(headset),
      isNot(UPowerDeviceArgument(device())),
    );
  });
}
