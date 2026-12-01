import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/model/bluetooth_manager_state.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_manager.dart';
import 'package:shell/overview/helm/control_panel/devices/model/helm_device.dart';
import 'package:shell/overview/helm/control_panel/devices/provider/devices.dart';
import 'package:shell/overview/helm/control_panel/devices/widget/devices_control.dart';
import 'package:shell/overview/helm/control_panel/network/widget/network_control.dart';

import 'devices_fakes.dart';

class _FakeBluetoothManager extends BluetoothManager {
  _FakeBluetoothManager(this._state);

  final Future<BluetoothManagerState> Function() _state;

  @override
  Future<BluetoothManagerState> build() => _state();
}

/// Pumps a probe reporting whether the Devices section shows a card.
Future<void> _pumpDevicesSection(
  WidgetTester tester,
  Future<BluetoothManagerState> Function() state, {
  List<HelmDevice> devices = const [],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        helmDevicesProvider.overrideWithValue(devices),
        bluetoothManagerProvider.overrideWith(
          () => _FakeBluetoothManager(state),
        ),
      ],
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) =>
              Text(devicesSection(ref) == null ? 'hidden' : 'shown'),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('Devices section', () {
    testWidgets('shows with an adapter', (tester) async {
      await _pumpDevicesSection(
        tester,
        () async => BluetoothManagerState(powered: true, discovering: false),
      );
      expect(find.text('shown'), findsOneWidget);
    });

    testWidgets('hides without an adapter', (tester) async {
      await _pumpDevicesSection(
        tester,
        () async => BluetoothManagerState(
          powered: false,
          discovering: false,
          hasAdapter: false,
        ),
      );
      expect(find.text('hidden'), findsOneWidget);
    });

    testWidgets('hides when BlueZ cannot be reached', (tester) async {
      await _pumpDevicesSection(
        tester,
        () async => throw StateError('org.bluez is not running'),
      );
      expect(find.text('hidden'), findsOneWidget);
    });

    testWidgets('shows a device with no adapter', (tester) async {
      await _pumpDevicesSection(
        tester,
        () async => throw StateError('org.bluez is not running'),
        devices: [HelmDevice(battery: FakeBattery('Mouse'))],
      );
      expect(find.text('shown'), findsOneWidget);
    });
  });

  group('Network card devices', () {
    test('wired devices come first, other kinds are left out', () {
      expect(
        networkCardDevices(const [
          ('wlan0', NetworkManagerDeviceType.wifi),
          ('lo', NetworkManagerDeviceType.generic),
          ('eth0', NetworkManagerDeviceType.ethernet),
          ('bridge', NetworkManagerDeviceType.bridge),
          ('eth1', NetworkManagerDeviceType.ethernet),
        ]),
        const [
          ('eth0', NetworkManagerDeviceType.ethernet),
          ('eth1', NetworkManagerDeviceType.ethernet),
          ('wlan0', NetworkManagerDeviceType.wifi),
        ],
      );
    });

    test('no network device gives no card', () {
      expect(
        networkCardDevices(const [('lo', NetworkManagerDeviceType.generic)]),
        isEmpty,
      );
    });
  });
}
