import 'dart:async';
import 'dart:io';

import 'package:bluez/bluez.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/model/bluetooth_manager_state.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/model/bluetooth_request.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_discovery.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_manager.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_requests.dart';
import 'package:shell/overview/helm/control_panel/devices/model/helm_device.dart';
import 'package:shell/overview/helm/control_panel/devices/provider/devices.dart';
import 'package:shell/overview/helm/control_panel/devices/widget/devices_control.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/model/power_profiles_state.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/battery_online.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/power_profiles.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/widget/battery_card.dart';
import 'package:shell/shared/bluez/provider/bluez_client.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:upower/upower.dart';

import 'devices_fakes.dart';

class _Manager extends BluetoothManager {
  _Manager({required this.powered, required this.discovering});

  final bool powered;
  final bool discovering;

  @override
  Future<BluetoothManagerState> build() async =>
      BluetoothManagerState(powered: powered, discovering: discovering);
}

List<String> _names(Iterable<HelmDevice> devices) => [
  for (final device in devices)
    [device.name, ?device.battery?.percentage.round()].join(' '),
];

Future<FakeBluezClient> _pumpCard(
  WidgetTester tester, {
  List<HelmDevice> devices = const [],
  List<FakeBluetoothDevice> available = const [],
  List<FakeBluetoothDevice> paired = const [],
  bool powered = true,
  bool discovering = false,
}) async {
  final client = FakeBluezClient();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        bluezClientProvider.overrideWith((ref) async => client),
        bluetoothManagerProvider.overrideWith(
          () => _Manager(powered: powered, discovering: discovering),
        ),
        helmDevicesProvider.overrideWithValue(devices),
        availableBluetoothDevicesProvider.overrideWithValue(available),
        pairedBluetoothDevicesProvider.overrideWithValue(paired),
      ],
      child: MaterialApp(
        localizationsDelegates: shellLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 400, child: DevicesControl(devices)),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return client;
}

DBusMethodErrorResponse _error(String name, [String message = '']) =>
    DBusMethodErrorResponse(name, [DBusString(message)]);

void main() {
  group('groupDevices', () {
    test('a battery joins the device whose address it carries', () {
      final devices = groupDevices(
        bluetooth: [
          FakeBluetoothDevice(
            'Headset',
            address: '14:3F:A6:10:79:DB',
            connected: true,
          ),
          FakeBluetoothDevice(
            'Pad',
            address: '20:74:CF:AC:31:A3',
            connected: true,
          ),
        ],
        batteries: [
          FakeBattery('WH-1000', serial: '14:3f:a6:10:79:db', percentage: 80),
          // The same one, reported by the kernel as well.
          FakeBattery('WH', nativePath: 'hid-14:3f:a6:10:79:db-battery'),
          FakeBattery(
            '',
            nativePath: '/org/bluez/hci0/dev_20_74_CF_AC_31_A3',
            percentage: 30,
          ),
          FakeBattery('Mouse', percentage: 27),
        ],
      );
      expect(_names(devices), ['Headset 80', 'Mouse 27', 'Pad 30']);
    });

    test('a battery without an address joins the connected namesake', () {
      final batteries = [FakeBattery('Logitech G502', percentage: 27)];
      FakeBluetoothDevice mouse({required bool connected}) =>
          FakeBluetoothDevice(
            'Logitech G502',
            connected: connected,
            paired: true,
          );
      expect(
        _names(
          groupDevices(
            bluetooth: [mouse(connected: true)],
            batteries: batteries,
          ),
        ),
        ['Logitech G502 27'],
      );
      // On its receiver: not the paired, absent one.
      expect(
        _names(
          groupDevices(
            bluetooth: [mouse(connected: false)],
            batteries: batteries,
          ),
        ),
        ['Logitech G502 27'],
      );
    });

    test('a battery that is not heard from tells no level', () {
      final receiver = FakeBattery('Mouse', serial: 'a0');
      final keyboard = FakeBattery('Keyboard', serial: 'c1');
      List<HelmDevice> group(List<UPowerDevice> batteries) => groupDevices(
        bluetooth: const [],
        batteries: batteries,
        isOnline: (battery) => battery != receiver,
      );
      final devices = group([receiver, keyboard]);
      expect(
        [for (final device in devices) (device.name, device.isBatteryOnline)],
        [('Keyboard', true), ('Mouse', false)],
      );
      // On its cable: heard from that way only.
      final cable = FakeBattery('Mouse', serial: 'a0', percentage: 80);
      expect(_names(group([receiver, cable])), ['Mouse 80']);
    });

    test('the kernel says whether a device is heard from', () {
      final root = Directory.systemTemp.createTempSync('veshell-power-');
      addTearDown(() => root.deleteSync(recursive: true));
      void supply(String name, String online) =>
          File('${root.path}/$name/online')
            ..createSync(recursive: true)
            ..writeAsStringSync(online);
      supply('hidpp_battery_0', '1\n');
      supply('hidpp_battery_1', '0\n');
      bool isOnline(String path) => isPowerSupplyOnline(path, root: root.path);
      expect(isOnline('hidpp_battery_0'), isTrue);
      expect(isOnline('hidpp_battery_1'), isFalse);
      expect(isOnline('/org/bluez/hci0/dev_14_3F'), isTrue);
      expect(isOnline(''), isTrue);
    });

    test('only the connected ones are on the card, by name', () {
      final bluetooth = [
        FakeBluetoothDevice('b', address: '1', paired: true),
        FakeBluetoothDevice('A', address: '2', paired: true),
        FakeBluetoothDevice('z', address: '3', connected: true),
        FakeBluetoothDevice('Y', address: '5', connected: true, paired: true),
        FakeBluetoothDevice('seen', address: '4'),
      ];
      expect(_names(groupDevices(bluetooth: bluetooth, batteries: const [])), [
        'Y',
        'z',
      ]);
      expect(
        [for (final device in pairedDevices(bluetooth)) device.name],
        ['A', 'b'],
      );
    });
  });

  test(
    'available devices have a name and are neither paired nor connected',
    () {
      final devices = availableDevices([
        FakeBluetoothDevice('phone'),
        FakeBluetoothDevice('', alias: '12-34-56-78-9A-BC'),
        FakeBluetoothDevice('Desk'),
        FakeBluetoothDevice('paired', paired: true),
        FakeBluetoothDevice('connected', connected: true),
      ]);
      expect([for (final device in devices) device.name], ['Desk', 'phone']);
    },
  );

  test('failures are named', () {
    BluetoothFailure? failure(Object error) =>
        bluetoothFailure(error, BluetoothActivity.pairing);
    expect(
      failure(BlueZAuthenticationCanceledException(_error('canceled'))),
      isNull,
    );
    expect(
      failure(BlueZAuthenticationFailedException(_error('failed'))),
      BluetoothFailure.pairingRefused,
    );
    expect(
      failure(BlueZFailedException(_error('f', 'br-connection-page-timeout'))),
      BluetoothFailure.notAnswering,
    );
    expect(
      failure(
        DBusMethodResponseException(DBusMethodErrorResponse.accessDenied()),
      ),
      BluetoothFailure.notAllowed,
    );
    expect(
      failure(BlueZFailedException(_error('f', 'other'))),
      BluetoothFailure.connectFailed,
    );
    expect(
      bluetoothFailure(StateError(''), null),
      BluetoothFailure.requestFailed,
    );
  });

  group('Requests', () {
    late FakeBluezClient client;
    late ProviderContainer container;
    late BluetoothRequests requests;

    setUp(() async {
      client = FakeBluezClient();
      container = ProviderContainer(
        overrides: [bluezClientProvider.overrideWith((ref) async => client)],
      );
      addTearDown(container.dispose);
      container.listen(bluetoothRequestsProvider, (_, _) {});
      requests = container.read(bluetoothRequestsProvider.notifier);
      await container.read(bluezClientProvider.future);
      await Future<void>.delayed(Duration.zero);
    });

    BluetoothRequest? request(FakeBluetoothDevice device) =>
        container.read(bluetoothRequestsProvider)[device.address];

    test('pairing trusts the device and connects to it', () async {
      final device = FakeBluetoothDevice('Phone');
      expect(await requests.pair(device), isTrue);
      expect(device.calls, ['pair', 'trusted true', 'connect']);
      expect(request(device), isNull);
    });

    test('a pairing that failed does not connect', () async {
      final device = FakeBluetoothDevice('Phone')
        ..onPair = () async =>
            throw BlueZAuthenticationFailedException(_error('failed'));
      expect(await requests.pair(device), isFalse);
      expect(device.calls, ['pair']);
      expect(request(device)?.failure, BluetoothFailure.pairingRefused);
    });

    test('a code is confirmed by the user', () async {
      final device = FakeBluetoothDevice('Phone');
      device.onPair = () async {
        final answer = client.agent!.requestConfirmation(device, 42);
        final prompt = request(device)?.prompt;
        expect((prompt! as PairingConfirmation).code, '000042');
        requests.answer(device.address, '000042');
        expect((await answer).response, isA<DBusMethodSuccessResponse>());
      };
      expect(await requests.pair(device), isTrue);
    });

    test('a PIN is given by the user', () async {
      final device = FakeBluetoothDevice('Keyboard');
      device.onPair = () async {
        final answer = client.agent!.requestPinCode(device);
        expect(request(device)?.prompt, isA<PairingCodeEntry>());
        requests.answer(device.address, '1234');
        final response = (await answer).response as DBusMethodSuccessResponse;
        expect(response.values, [const DBusString('1234')]);
      };
      expect(await requests.pair(device), isTrue);
    });

    test('cancelling refuses what is asked, without a failure', () async {
      final device = FakeBluetoothDevice('Phone');
      device.onPair = () async {
        final answer = client.agent!.requestConfirmation(device, 1);
        unawaited(requests.cancelPairing(device));
        expect((await answer).response, isA<DBusMethodErrorResponse>());
        throw BlueZAuthenticationRejectedException(_error('rejected'));
      };
      expect(await requests.pair(device), isFalse);
      expect(request(device), isNull);
      expect(device.calls, ['pair', 'cancelPairing']);
    });

    test('a device the user is not pairing is refused', () async {
      final device = FakeBluetoothDevice('Stranger');
      final agent = client.agent!;
      expect(
        (await agent.requestConfirmation(device, 1)).response,
        isA<DBusMethodErrorResponse>(),
      );
      expect(
        (await agent.requestAuthorization(device)).response,
        isA<DBusMethodErrorResponse>(),
      );
      expect(
        (await agent.authorizeService(
          device,
          BlueZUUID.short(0x110b),
        )).response,
        isA<DBusMethodErrorResponse>(),
      );
    });

    test('a request in progress is not doubled', () async {
      final connecting = Completer<void>();
      final device = FakeBluetoothDevice('Phone')
        ..onConnect = () => connecting.future;
      final first = requests.connect(device);
      expect(request(device)?.activity, BluetoothActivity.connecting);
      expect(await requests.connect(device), isFalse);
      connecting.complete();
      expect(await first, isTrue);
      expect(device.calls, ['connect']);
    });
  });

  test('the search stops with its last listener', () async {
    final client = FakeBluezClient();
    final container = ProviderContainer(
      overrides: [
        bluezClientProvider.overrideWith((ref) async => client),
        bluetoothManagerProvider.overrideWith(
          () => _Manager(powered: true, discovering: false),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(bluetoothManagerProvider.future);
    final subscription = container.listen(
      bluetoothDiscoveryProvider,
      (_, _) {},
    );
    await container.read(bluetoothDiscoveryProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(client.adapter.calls.last, 'start');
    subscription.close();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(client.adapter.calls.last, 'stop');
  });

  group('Card', () {
    testWidgets('the header only says that Bluetooth is off', (tester) async {
      final mouse = HelmDevice(battery: FakeBattery('Mouse'));
      await _pumpCard(tester, devices: [mouse]);
      expect(find.text('Bluetooth is off'), findsNothing);
      expect(find.text('Mouse'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await _pumpCard(tester, devices: [mouse], powered: false);
      expect(find.text('Bluetooth is off'), findsOneWidget);
    });

    testWidgets('a battery shows as an icon and a percentage', (tester) async {
      await _pumpCard(
        tester,
        devices: [
          HelmDevice(battery: FakeBattery('Mouse', percentage: 27)),
          HelmDevice(
            battery: FakeBattery(
              'Keyboard',
              nativePath: '/sys/other',
              percentage: 80,
              state: UPowerDeviceState.charging,
            ),
          ),
        ],
      );
      Finder icon(IconData data) => find.byWidgetPredicate(
        (widget) => widget is ShellIcon && widget.icon == data,
      );
      expect(find.text('27%'), findsOneWidget);
      expect(icon(MdiIcons.battery30), findsOneWidget);
      expect(icon(MdiIcons.batteryCharging90), findsOneWidget);
      expect(find.byType(Slider), findsNothing);
    });

    testWidgets('a device that is not heard from shows no level', (
      tester,
    ) async {
      await _pumpCard(
        tester,
        devices: [
          HelmDevice(
            battery: FakeBattery('Mouse', percentage: 27),
            isBatteryOnline: false,
          ),
        ],
      );
      expect(find.text('Mouse'), findsOneWidget);
      expect(find.text('27%'), findsNothing);
    });

    testWidgets('a tap on a row disconnects', (tester) async {
      final device = FakeBluetoothDevice('Headset', connected: true);
      await _pumpCard(tester, devices: [HelmDevice(bluetooth: device)]);
      await tester.tap(find.text('Headset'));
      await tester.pump();
      expect(device.calls, ['disconnect']);
    });

    testWidgets('the paired devices are behind the add button', (tester) async {
      final device = FakeBluetoothDevice('Headset', paired: true);
      await _pumpCard(tester, paired: [device]);
      expect(find.text('Headset'), findsNothing);
      await tester.tap(find.byTooltip('Add a device'));
      await tester.pumpAndSettle();
      expect(find.text('Paired'), findsOneWidget);
      expect(find.text('Available'), findsOneWidget);
      expect(find.text('No devices found'), findsOneWidget);
      // Connecting closes the card.
      await tester.tap(find.text('Headset'));
      await tester.pumpAndSettle();
      expect(device.calls, ['connect']);
      expect(find.text('Paired'), findsNothing);
    });

    testWidgets('failing to connect keeps the card open, and says why', (
      tester,
    ) async {
      final device = FakeBluetoothDevice('Headset', paired: true)
        ..onConnect = () async =>
            throw BlueZFailedException(_error('f', 'page-timeout'));
      await _pumpCard(tester, paired: [device]);
      await tester.tap(find.byTooltip('Add a device'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Headset'));
      await tester.pumpAndSettle();
      expect(find.text('The device does not answer'), findsOneWidget);
      expect(find.text('Paired'), findsOneWidget);
    });

    testWidgets('the Bluetooth toggle shows what it does', (tester) async {
      Finder icon(IconData data) => find.byWidgetPredicate(
        (widget) => widget is ShellIcon && widget.icon == data,
      );
      await _pumpCard(tester);
      expect(icon(MdiIcons.bluetoothOff), findsOneWidget);
      expect(find.byTooltip('Turn Bluetooth off'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await _pumpCard(tester, powered: false);
      expect(icon(MdiIcons.bluetooth), findsOneWidget);
      expect(find.byTooltip('Turn Bluetooth on'), findsOneWidget);
    });

    testWidgets('forgetting takes opening the menu', (tester) async {
      await _pumpCard(
        tester,
        devices: [
          HelmDevice(bluetooth: FakeBluetoothDevice('H', connected: true)),
        ],
      );
      expect(find.text('Forget'), findsNothing);
      await tester.tap(find.byType(PopupMenuButton<void>));
      await tester.pumpAndSettle();
      expect(find.text('Forget'), findsOneWidget);
    });

    testWidgets('adding is disabled while Bluetooth is off', (tester) async {
      await _pumpCard(tester, powered: false);
      await tester.tap(find.byTooltip('Add a device'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Scan again'), findsNothing);
    });

    testWidgets('the opened list says what the search found', (tester) async {
      await _pumpCard(tester);
      await tester.tap(find.byTooltip('Add a device'));
      await tester.pumpAndSettle();
      expect(find.text('No devices found'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await _pumpCard(tester, discovering: true);
      await tester.tap(find.byTooltip('Add a device'));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Searching for devices…'), findsOneWidget);
    });

    testWidgets('pairing shows its code, and closes once paired', (
      tester,
    ) async {
      final device = FakeBluetoothDevice('Phone');
      final client = await _pumpCard(tester, available: [device]);
      device.onPair = () async {
        final response = await client.agent!.requestConfirmation(
          device,
          123456,
        );
        expect(response.response, isA<DBusMethodSuccessResponse>());
      };
      await tester.tap(find.byTooltip('Add a device'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Phone'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('123456'), findsOneWidget);
      await tester.tap(find.text('Pair'));
      await tester.pumpAndSettle();
      expect(device.calls, ['pair', 'trusted true', 'connect']);
      expect(find.text('Phone'), findsNothing);
      expect(find.byTooltip('Add a device'), findsOneWidget);
    });
  });

  testWidgets('the battery card says what it is doing', (tester) async {
    Future<String> status(FakeBattery battery) async {
      late String result;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: shellLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              result = batteryStatus(context, battery);
              return const SizedBox();
            },
          ),
        ),
      );
      return result;
    }

    expect(
      await status(FakeBattery('', timeToEmpty: 7800, energyRate: 8.41)),
      '2 h 10 min left · 8.4 W',
    );
    expect(
      await status(
        FakeBattery('', state: UPowerDeviceState.charging, timeToFull: 2700),
      ),
      '45 min until full',
    );
    expect(
      await status(FakeBattery('', state: UPowerDeviceState.charging)),
      'Charging',
    );
    expect(
      await status(FakeBattery('', state: UPowerDeviceState.fullyCharged)),
      'Fully charged',
    );
    expect(await status(FakeBattery('')), '');
    expect(await status(FakeBattery('', timeToEmpty: 7200)), '2 h left');
  });

  testWidgets('the battery card shows the charge', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          powerProfilesServiceProvider.overrideWithValue(_NoProfiles()),
        ],
        child: MaterialApp(
          localizationsDelegates: shellLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 380,
              child: BatteryCard(
                FakeBattery('', percentage: 71.6, timeToEmpty: 7800),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('72%'), findsOneWidget);
    expect(find.text('2 h 10 min left'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _NoProfiles extends Fake implements PowerProfilesService {
  @override
  Future<PowerProfilesState?> read() async => null;
}
