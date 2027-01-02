import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:pulseaudio/pulseaudio.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/display/provider/display_brightness.dart';
import 'package:shell/overview/helm/widget/helm_card_anchor.dart';
import 'package:shell/overview/model/helm_card.dart';
import 'package:shell/overview/model/overview_content.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/settings/provider/state/wheel_scroll_factor_setting.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_devices.dart';
import 'package:shell/shared/provider/now_date_time.dart';
import 'package:shell/shared/pulseaudio/provider/default_sink.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_audio.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_server_info.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_sink_list.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_source_list.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_source_output_list.dart';
import 'package:shell/shared/widget/scroll_stepper.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/status_bar/model/clock_format.dart';
import 'package:shell/status_bar/model/status_bar_style.dart';
import 'package:shell/status_bar/provider/status_bar_settings.dart';
import 'package:shell/status_bar/widget/status_bar_items.dart';
import 'package:shell/status_bar/widget/status_vertical_panel.dart';
import 'package:shell/theme/provider/monospace_font_family.dart';

class _FakeClient extends PulseClient {
  final volumes = <double>[];
  final mutes = <bool>[];
  final sourceMutes = <(String, bool)>[];

  @override
  Future<PulseAudioClient> build() => Completer<PulseAudioClient>().future;

  @override
  void setSinkVolume(String name, double value) => volumes.add(value);

  @override
  void setSinkMute(String name, bool value) => mutes.add(value);

  @override
  void setSourceMute(String name, bool value) => sourceMutes.add((name, value));
}

class _FakeServerInfo extends PulseServerInfo {
  @override
  Future<PulseAudioServerInfo> build() async => const PulseAudioServerInfo(
    name: '',
    version: '',
    defaultSinkName: 'sink',
    defaultSourceName: 'source2',
  );
}

class _FakeSourceList extends PulseSourceList {
  _FakeSourceList(this.sources);

  final List<PulseAudioSource> sources;

  @override
  Future<List<PulseAudioSource>> build() async => sources;
}

class _FakeSourceOutputList extends PulseSourceOutputList {
  _FakeSourceOutputList(this.outputs);

  final List<PulseAudioSourceOutput> outputs;

  @override
  Future<IList<PulseAudioSourceOutput>> build() async => outputs.lock;
}

PulseAudioSource _source(
  int index, {
  bool mute = false,
  bool monitor = false,
}) => PulseAudioSource(
  index: index,
  name: 'source$index',
  description: '',
  mute: mute,
  volume: 0.8,
  isMonitor: monitor,
);

PulseAudioSourceOutput _output(
  int source, {
  String application = 'App',
  bool corked = false,
  bool meter = false,
}) => PulseAudioSourceOutput(
  index: source * 10,
  sourceIndex: source,
  name: '',
  applicationName: application,
  corked: corked,
  isPeakDetect: meter,
);

class _FakeWired extends Fake implements NetworkManagerDeviceWired {
  @override
  int get speed => 2500;
}

class _FakeIp4Config extends Fake implements NetworkManagerIP4Config {
  @override
  List<Map<String, dynamic>> get addressData => [
    {'address': '192.168.1.5', 'prefix': 24},
  ];
}

class _FakeDevice extends Fake implements NetworkManagerDevice {
  _FakeDevice(this.deviceType, this.state);

  @override
  final NetworkManagerDeviceType deviceType;
  @override
  final NetworkManagerDeviceState state;
  @override
  NetworkManagerDeviceWired? get wired => _FakeWired();
  @override
  NetworkManagerDeviceWireless? get wireless => null;
  @override
  NetworkManagerIP4Config? get ip4Config => _FakeIp4Config();
  @override
  Stream<List<String>> get propertiesChanged => const Stream.empty();
}

class _FakeDevices extends NmDevices {
  _FakeDevices(this.devices);

  final Map<String, NetworkManagerDevice> devices;

  @override
  Future<ISet<String>> build() async => devices.keys.toISet();

  @override
  NetworkManagerDevice? getDevice(String address) => devices[address];
}

class _FakeSinkList extends PulseSinkList {
  @override
  Future<List<PulseAudioSink>> build() async => [];
}

class _FakeSink extends Fake implements PulseAudioSink {
  _FakeSink({required this.volume, required this.mute});

  @override
  final double volume;
  @override
  final bool mute;
  @override
  String get name => 'sink';
}

class _FakeDefaultSink extends DefaultPulseSink {
  _FakeDefaultSink(this.sink);

  final PulseAudioSink sink;

  @override
  PulseAudioSink? build() => sink;
}

class _FakeBrightness extends DisplayBrightness {
  _FakeBrightness(this.initial);

  final double? initial;
  final sets = <double>[];

  @override
  double? build() => initial;

  @override
  void set(double fraction) {
    sets.add(fraction);
    state = fraction;
  }
}

StatusBarSettings _settings({
  bool volume = false,
  bool brightness = false,
  bool clock = false,
  bool microphone = false,
  bool network = false,
}) => (
  style: StatusBarStyle.notch,
  showClock: clock,
  clockFormat: ClockFormat.locale,
  showKeyboardLayout: false,
  showSystemTray: false,
  showWifi: network,
  showEthernet: network,
  showVolume: volume,
  showMicrophone: microphone,
  showBrightness: brightness,
  showBattery: false,
  showBatteryPercentage: false,
);

void main() {
  late _FakeClient client;
  late _FakeBrightness brightnessNotifier;
  late List<int> outerSteps;

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget child, {
    StatusBarSettings? settings,
    double volume = 0.5,
    bool mute = false,
    List<PulseAudioSource> sources = const [],
    List<PulseAudioSourceOutput> outputs = const [],
    Map<String, NetworkManagerDevice> devices = const {},
    double? brightness,
  }) async {
    client = _FakeClient();
    brightnessNotifier = _FakeBrightness(brightness);
    outerSteps = [];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          wheelScrollFactorSettingProvider.overrideWithValue(1),
          monospaceFontFamilyProvider.overrideWithValue(
            const AsyncData('Test Mono'),
          ),
          nowDateTimeProvider.overrideWithValue(DateTime(2026, 12)),
          statusBarSettingsProvider.overrideWithValue(settings ?? _settings()),
          pulseClientProvider.overrideWith(() => client),
          displayBrightnessProvider.overrideWith(() => brightnessNotifier),
          pulseServerInfoProvider.overrideWith(_FakeServerInfo.new),
          nmDevicesProvider.overrideWith(() => _FakeDevices(devices)),
          nmClientProvider.overrideWith(
            (ref) => Completer<NetworkManagerClient>().future,
          ),
          pulseSinkListProvider.overrideWith(_FakeSinkList.new),
          pulseSourceListProvider.overrideWith(() => _FakeSourceList(sources)),
          pulseSourceOutputListProvider.overrideWith(
            () => _FakeSourceOutputList(outputs),
          ),
          defaultPulseSinkProvider.overrideWith(
            () => _FakeDefaultSink(_FakeSink(volume: volume, mute: mute)),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: CurrentScreenId(
            screenId: 'test',
            child: Material(
              child: ScrollStepper(
                onStep: outerSteps.add,
                child: Center(child: child),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(Center).first));
  }

  Future<void> wheel(WidgetTester tester, Finder finder, double dy) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse)
      ..hover(tester.getCenter(finder));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await tester.pumpAndSettle();
  }

  group('Volume', () {
    final icon = find.byType(ShellIcon);

    testWidgets('scrolling changes it and shows its value', (tester) async {
      await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(volume: true),
      );
      await wheel(tester, icon, -53);
      await wheel(tester, icon, -53);
      expect(client.volumes[0], closeTo(0.55, 1e-9));
      // From the volume asked for, which the sink has not reported yet.
      expect(client.volumes[1], closeTo(0.6, 1e-9));
      expect(find.text('50%'), findsOneWidget);
      // The status bar's own scrolling is left alone.
      expect(outerSteps, isEmpty);
    });

    testWidgets('a touchpad only scrolls the volume', (tester) async {
      await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(volume: true),
      );
      final center = tester.getCenter(icon);
      final pointer = TestPointer(2, PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(pointer.panZoomStart(center));
      await tester.sendEventToBinding(
        pointer.panZoomUpdate(center, pan: const Offset(0, -80)),
      );
      await tester.sendEventToBinding(pointer.panZoomEnd());
      await tester.pumpAndSettle();
      expect(client.volumes.single, closeTo(0.45, 1e-9));
      expect(outerSteps, isEmpty);
    });

    testWidgets('it stops at its bounds', (tester) async {
      await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(volume: true),
        volume: 0.98,
      );
      await wheel(tester, icon, -53);
      await wheel(tester, icon, -53);
      expect(client.volumes, [1]);
    });

    testWidgets('a boosted volume is not lowered by raising it', (
      tester,
    ) async {
      await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(volume: true),
        volume: 1.2,
      );
      await wheel(tester, icon, -53);
      expect(client.volumes, isEmpty);
    });

    testWidgets('raising it unmutes', (tester) async {
      await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(volume: true),
        mute: true,
      );
      await wheel(tester, icon, 53);
      expect(client.mutes, isEmpty);
      await wheel(tester, icon, -53);
      expect(client.mutes, [false]);
    });

    testWidgets('a click shows its card, a middle or secondary one mutes', (
      tester,
    ) async {
      final container = await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(volume: true),
      );
      await tester.tap(icon);
      await tester.pumpAndSettle();
      expect(client.mutes, isEmpty);
      final overview = container.read(overviewStateProvider('test'));
      expect(overview.isDisplayed, isTrue);
      expect(overview.revealedCard, HelmCard.volume);
      await tester.tap(icon, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(icon, buttons: kTertiaryButton);
      await tester.pumpAndSettle();
      // The fake keeps the device unmuted: both ask to mute it.
      expect(client.mutes, [true, true]);
    });
  });

  group('Brightness', () {
    final icon = find.byType(ShellIcon);

    testWidgets('is hidden without a backlight', (tester) async {
      await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(brightness: true),
      );
      expect(icon, findsNothing);
    });

    testWidgets('scrolling changes it, within its bounds', (tester) async {
      await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(brightness: true),
        brightness: 0.5,
      );
      await wheel(tester, icon, -wheelPixelsPerNotch);
      expect(brightnessNotifier.sets.last, closeTo(0.55, 1e-9));
      expect(find.byTooltip('Brightness · 55%'), findsOneWidget);
      await wheel(tester, icon, wheelPixelsPerNotch * 20);
      expect(brightnessNotifier.sets.last, minUserBrightness);
      expect(outerSteps, isEmpty);
    });

    testWidgets('a click shows the Display card, other buttons nothing', (
      tester,
    ) async {
      final container = await pump(
        tester,
        const StatusBarIcons(),
        settings: _settings(brightness: true),
        brightness: 0.5,
      );
      await tester.tap(icon, buttons: kSecondaryButton);
      await tester.tap(icon, buttons: kTertiaryButton);
      await tester.pumpAndSettle();
      expect(container.read(overviewStateProvider('test')).isDisplayed, false);
      expect(brightnessNotifier.sets, isEmpty);
      await tester.tap(icon);
      final overview = container.read(overviewStateProvider('test'));
      expect(overview.isDisplayed, isTrue);
      expect(overview.revealedCard, HelmCard.display);
    });
  });

  group('Microphone', () {
    Future<void> pumpMicrophone(
      WidgetTester tester,
      List<PulseAudioSourceOutput> outputs, {
      bool mute = false,
    }) => pump(
      tester,
      const StatusBarIcons(),
      settings: _settings(microphone: true),
      sources: [
        _source(1),
        _source(2, mute: mute),
        _source(3, monitor: true),
      ],
      outputs: outputs,
    );

    testWidgets('is only shown while recording', (tester) async {
      await pumpMicrophone(tester, [
        _output(1, corked: true),
        _output(2, meter: true),
        _output(3),
      ]);
      expect(find.byType(ShellIcon), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await pumpMicrophone(tester, [_output(1)]);
      expect(find.byType(ShellIcon), findsOneWidget);
      expect(find.byTooltip('App\n80%'), findsOneWidget);
    });

    testWidgets('is the default one when several record', (tester) async {
      await pumpMicrophone(tester, [
        _output(1),
        _output(2, application: 'Call'),
      ]);
      expect(find.byTooltip('Call\n80%'), findsOneWidget);
    });

    testWidgets('stays shown muted, and a secondary click unmutes it', (
      tester,
    ) async {
      await pumpMicrophone(tester, [_output(2)], mute: true);
      expect(find.byTooltip('App\nMuted · 80%'), findsOneWidget);
      await tester.tap(find.byType(ShellIcon), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(client.sourceMutes, [('source2', false)]);
    });
  });

  group('Network', () {
    Future<ProviderContainer> pumpNetwork(
      WidgetTester tester, {
      NetworkManagerDeviceState? wired,
      NetworkManagerDeviceState? wifi,
    }) => pump(
      tester,
      const StatusBarIcons(),
      settings: _settings(network: true),
      devices: {
        if (wifi != null)
          'wlan0': _FakeDevice(NetworkManagerDeviceType.wifi, wifi),
        if (wired != null)
          'eth0': _FakeDevice(NetworkManagerDeviceType.ethernet, wired),
      },
    );
    List<IconData?> icons(WidgetTester tester) => [
      for (final icon in tester.widgetList<ShellIcon>(find.byType(ShellIcon)))
        icon.icon,
    ];

    testWidgets('a wired connection stands for a Wi-Fi without one', (
      tester,
    ) async {
      final container = await pumpNetwork(
        tester,
        wired: NetworkManagerDeviceState.activated,
        wifi: NetworkManagerDeviceState.disconnected,
      );
      expect(icons(tester), [MdiIcons.ethernet]);
      expect(
        find.byTooltip('Ethernet\nConnected · 2.5 Gb/s\n192.168.1.5'),
        findsOneWidget,
      );
      await tester.tap(find.byType(ShellIcon));
      expect(
        container.read(overviewStateProvider('test')).revealedCard,
        HelmCard.network,
      );
    });

    testWidgets('an unplugged cable leaves it to Wi-Fi', (tester) async {
      await pumpNetwork(
        tester,
        wired: NetworkManagerDeviceState.unavailable,
        wifi: NetworkManagerDeviceState.disconnected,
      );
      expect(icons(tester), [MdiIcons.wifiOff]);
    });

    testWidgets('a machine without Wi-Fi shows it is off', (tester) async {
      await pumpNetwork(tester, wired: NetworkManagerDeviceState.unavailable);
      expect(icons(tester), [MdiIcons.ethernetOff]);
    });
  });

  testWidgets('the clock gives the date and shows the notifications', (
    tester,
  ) async {
    final container = await pump(
      tester,
      const StatusBarClock(),
      settings: _settings(clock: true),
    );
    final date = DateFormat.yMMMMEEEEd('en').format(DateTime.now());
    expect(find.byTooltip(date), findsOneWidget);
    await tester.tap(find.byType(Text).first);
    final overview = container.read(overviewStateProvider('test'));
    expect(overview.selectedContentId, helmContentId);
    expect(overview.revealedCard, HelmCard.notifications);
  });

  group('Vertical panel', () {
    Widget panel({double height = 400}) => SizedBox(
      width: 48,
      height: height,
      child: const Align(
        alignment: Alignment.bottomCenter,
        child: StatusVerticalPanel(),
      ),
    );

    testWidgets('stacks its items, the clock last', (tester) async {
      await pump(
        tester,
        panel(),
        settings: _settings(volume: true, brightness: true, clock: true),
        brightness: 0.5,
      );
      final icons = find.byType(ShellIcon);
      expect(icons, findsNWidgets(2));
      final lines = find.descendant(
        of: find.byType(StatusBarClock),
        matching: find.byType(Text),
      );
      // English counts twelve hours.
      expect(lines, findsNWidgets(3));
      final centers = [
        for (final finder in [icons, lines])
          for (var i = 0; i < finder.evaluate().length; i++)
            tester.getCenter(finder.at(i)),
      ];
      for (var i = 1; i < centers.length; i++) {
        expect(centers[i].dx, moreOrLessEquals(centers[0].dx));
        expect(centers[i].dy, greaterThan(centers[i - 1].dy));
      }
      expect(tester.widget<Text>(lines.first).style!.fontFamily, 'Test Mono');
    });

    testWidgets('shows its tooltips beside it', (tester) async {
      await pump(tester, panel(), settings: _settings(volume: true));
      final icon = find.byType(ShellIcon);
      await wheel(tester, icon, -53);
      final tooltip = tester.getRect(find.text('50%'));
      final item = tester.getRect(
        find.ancestor(of: icon, matching: find.byType(InkWell)),
      );
      expect(item.width, 48);
      expect(tooltip.overlaps(item), isFalse);
      expect(tooltip.center.dy, moreOrLessEquals(item.center.dy, epsilon: 1));
      expect(outerSteps, isEmpty);
    });

    testWidgets('keeps the clock in view without room', (tester) async {
      await pump(
        tester,
        panel(height: 80),
        settings: _settings(volume: true, brightness: true, clock: true),
        brightness: 0.5,
      );
      expect(find.byType(StatusBarClock).hitTestable(), findsOneWidget);
      expect(find.byType(ShellIcon).first.hitTestable(), findsNothing);
    });
  });

  test('the vertical clock follows its format', () {
    final time = DateTime(2026, 12, 1, 15, 4);
    expect(ClockFormat.twentyFourHour.verticalLines(time, 'en'), ['15', '04']);
    expect(ClockFormat.twelveHour.verticalLines(time, 'en'), [
      '03',
      '04',
      'PM',
    ]);
    expect(ClockFormat.locale.verticalLines(time, 'fr'), ['15', '04']);
    expect(ClockFormat.locale.verticalLines(time, 'en'), ['03', '04', 'PM']);
  });

  group('HelmCardAnchor', () {
    Widget anchor({bool Function()? onReveal}) => SizedBox(
      height: 200,
      child: SingleChildScrollView(
        child: Column(
          children: [
            const SizedBox(height: 1000),
            HelmCardAnchor(
              card: HelmCard.battery,
              onReveal: onReveal,
              child: const SizedBox(height: 50, child: Text('card')),
            ),
          ],
        ),
      ),
    );

    testWidgets('scrolls to its card, once', (tester) async {
      var reveals = 0;
      final container = await pump(
        tester,
        anchor(
          onReveal: () {
            reveals++;
            return true;
          },
        ),
      );
      expect(find.text('card').hitTestable(), findsNothing);
      container
          .read(overviewStateProvider('test').notifier)
          .showHelmCard(HelmCard.battery);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('card').hitTestable(), findsOneWidget);
      expect(reveals, 1);
      expect(
        container.read(overviewStateProvider('test')).revealedCard,
        isNull,
      );
    });

    testWidgets('leaves the other cards alone', (tester) async {
      final container = await pump(tester, anchor());
      final notifier = container.read(overviewStateProvider('test').notifier)
        ..showHelmCard(HelmCard.wifi);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('card').hitTestable(), findsNothing);
      notifier.hide();
      expect(
        container.read(overviewStateProvider('test')).revealedCard,
        isNull,
      );
    });
  });
}
