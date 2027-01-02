import 'dart:convert';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/model/monitor_configuration.serializable.dart';
import 'package:shell/monitor/model/screen_configuration.serializable.dart';
import 'package:shell/monitor/provider/active_monitor_ids.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/model/screen_manager_state.serializable.dart';
import 'package:shell/screen/provider/screen_manager.dart';

/// A [MonitorConfigurationState] with a fixed starting value and no persisted
/// storage, so the notifier's in-memory layout operations can be tested.
class _FakeMonitorConfigurationState extends MonitorConfigurationState {
  _FakeMonitorConfigurationState(this.initial);

  final MonitorConfiguration initial;

  @override
  MonitorConfiguration build(MonitorId monitorId) => initial;
}

ScreenConfiguration _screen(String screenId, {int flex = 50}) =>
    ScreenConfiguration(flex: flex, screenId: screenId);

MonitorConfiguration _configuration(List<ScreenConfiguration> screens) =>
    MonitorConfiguration(
      screenList: screens.lock,
      displayMode: ScreenDisplayMode.splitHorizontal,
    );

/// A screen manager without persisted storage.
class _FakeScreenManager extends ScreenManager {
  _FakeScreenManager([this.screenIds = const ISetConst({})]);

  final ISet<ScreenId> screenIds;

  @override
  ScreenManagerState build() => ScreenManagerState(screenIds: screenIds);

  void forget(ScreenId screenId) {
    state = state.copyWith(screenIds: state.screenIds.remove(screenId));
  }
}

late ProviderContainer container;

MonitorConfigurationState notifierFor(MonitorConfiguration configuration) {
  container = ProviderContainer(
    overrides: [
      screenManagerProvider.overrideWith(
        () => _FakeScreenManager({'a', 'b', 'c', 'd'}.lock),
      ),
      activeMonitorIdsProvider.overrideWithValue({'DP-1'}.lock),
      monitorConfigurationStateProvider(
        'DP-1',
      ).overrideWith(() => _FakeMonitorConfigurationState(configuration)),
    ],
  );
  addTearDown(container.dispose);
  return container.read(monitorConfigurationStateProvider('DP-1').notifier);
}

/// Two connected monitors, `DP-1` and `HDMI-1`, with the given layouts.
ProviderContainer twoMonitors(
  MonitorConfiguration dp,
  MonitorConfiguration hdmi, {
  ISet<ScreenId> screenIds = const ISetConst({}),
}) {
  final twoMonitorContainer = ProviderContainer(
    overrides: [
      screenManagerProvider.overrideWith(() => _FakeScreenManager(screenIds)),
      activeMonitorIdsProvider.overrideWithValue({'DP-1', 'HDMI-1'}.lock),
      monitorConfigurationStateProvider(
        'DP-1',
      ).overrideWith(() => _FakeMonitorConfigurationState(dp)),
      monitorConfigurationStateProvider(
        'HDMI-1',
      ).overrideWith(() => _FakeMonitorConfigurationState(hdmi)),
    ],
  );
  addTearDown(twoMonitorContainer.dispose);
  return twoMonitorContainer;
}

List<String> screenIdsOf(ProviderContainer container, MonitorId monitorId) =>
    container
        .read(monitorConfigurationStateProvider(monitorId))
        .screenList
        .map((screen) => screen.screenId)
        .toList();

void main() {
  test('a fresh configuration is empty and not initialized', () {
    final notifier = notifierFor(_configuration([]));

    expect(notifier.state.screenList, isEmpty);
    expect(notifier.isInitialized, isFalse);
  });

  test('adding a screen marks the configuration initialized', () {
    final notifier = notifierFor(_configuration([]))
      ..addNewScreenConfiguration('a');

    expect(notifier.isInitialized, isTrue);
    expect(notifier.state.screenList, hasLength(1));
    expect(notifier.state.screenList.single.screenId, 'a');
    expect(notifier.state.screenList.single.flex, 100);
    expect(notifier.state.screenList.single.primaryForMonitor, 'DP-1');
  });

  test('adding a second screen keeps the first as primary', () {
    final notifier = notifierFor(_configuration([]))
      ..addNewScreenConfiguration('a')
      ..addNewScreenConfiguration('b');

    expect(notifier.state.screenList, hasLength(2));
    expect(notifier.state.screenList.first.primaryForMonitor, 'DP-1');
    expect(notifier.state.screenList.last.primaryForMonitor, isNull);
  });

  test('removing a screen removes only the requested id', () {
    final notifier = notifierFor(_configuration([_screen('a'), _screen('b')]))
      ..removeScreenConfiguration('a');

    expect(notifier.state.screenList, hasLength(1));
    expect(notifier.state.screenList.single.screenId, 'b');
  });

  test('removing an unknown screen is a no-op', () {
    final notifier = notifierFor(_configuration([_screen('a'), _screen('b')]))
      ..removeScreenConfiguration('ghost');

    expect(notifier.state.screenList, hasLength(2));
  });

  test('replacing a screen id keeps flex and position', () {
    final notifier = notifierFor(
      _configuration([_screen('a', flex: 70), _screen('b', flex: 30)]),
    )..replaceScreenIdByScreenId('a', 'c');

    expect(notifier.state.screenList.map((screen) => screen.screenId), [
      'c',
      'b',
    ]);
    expect(notifier.state.screenList.map((screen) => screen.flex), [70, 30]);
  });

  test('swapping two screen ids exchanges them', () {
    final notifier = notifierFor(
      _configuration([_screen('a', flex: 70), _screen('b', flex: 30)]),
    )..swapScreenIds('a', 'b');

    expect(notifier.state.screenList.map((screen) => screen.screenId), [
      'b',
      'a',
    ]);
    expect(notifier.state.screenList.map((screen) => screen.flex), [70, 30]);
  });

  test('updating the flex of one screen leaves the others untouched', () {
    final notifier = notifierFor(_configuration([_screen('a'), _screen('b')]));

    notifier.updateFlexForConfiguration(notifier.state.screenList.first, 80);

    expect(notifier.state.screenList.map((screen) => screen.flex), [80, 50]);
  });

  test('showing a screen of another monitor trades the two screens', () {
    final container = twoMonitors(
      _configuration([_screen('a', flex: 70), _screen('b', flex: 30)]),
      _configuration([_screen('c', flex: 100)]),
    );

    container
        .read(monitorConfigurationStateProvider('HDMI-1').notifier)
        .showScreenInPlaceOf('c', 'b');

    expect(screenIdsOf(container, 'DP-1'), ['a', 'c']);
    expect(screenIdsOf(container, 'HDMI-1'), ['b']);
    expect(
      container
          .read(monitorConfigurationStateProvider('DP-1'))
          .screenList
          .map((screen) => screen.flex),
      [70, 30],
    );
  });

  test('a split screen trades places with another monitor\'s screen', () {
    final container = twoMonitors(
      _configuration([_screen('a', flex: 70), _screen('b', flex: 30)]),
      _configuration([_screen('c', flex: 100)]),
    );

    container
        .read(monitorConfigurationStateProvider('DP-1').notifier)
        .showScreenInPlaceOf('b', 'c');

    expect(screenIdsOf(container, 'DP-1'), ['a', 'c']);
    expect(screenIdsOf(container, 'HDMI-1'), ['b']);
  });

  test('showing a screen of the same monitor swaps it in place', () {
    final container = twoMonitors(
      _configuration([_screen('a'), _screen('b')]),
      _configuration([_screen('c')]),
    );

    container
        .read(monitorConfigurationStateProvider('DP-1').notifier)
        .showScreenInPlaceOf('a', 'b');

    expect(screenIdsOf(container, 'DP-1'), ['b', 'a']);
    expect(screenIdsOf(container, 'HDMI-1'), ['c']);
  });

  test('showing a screen no monitor shows replaces the current one', () {
    final container = twoMonitors(
      _configuration([_screen('a'), _screen('b')]),
      _configuration([_screen('c')]),
    );

    container
        .read(monitorConfigurationStateProvider('HDMI-1').notifier)
        .showScreenInPlaceOf('c', 'd');

    expect(screenIdsOf(container, 'DP-1'), ['a', 'b']);
    expect(screenIdsOf(container, 'HDMI-1'), ['d']);
  });

  test('a dragged split comes back when the screen count does', () {
    final notifier = notifierFor(_configuration([]))
      ..addNewScreenConfiguration('a')
      ..addNewScreenConfiguration('b');
    notifier
      ..updateFlexForConfiguration(notifier.state.screenList.first, 80)
      ..updateFlexForConfiguration(notifier.state.screenList.last, 20)
      ..removeLastScreenConfiguration();

    expect(notifier.state.screenList.single.flex, 100);

    notifier.addNewScreenConfiguration('c');

    expect(notifier.state.screenList.map((screen) => screen.flex), [80, 20]);
  });

  test('each screen count keeps its own split', () {
    List<int> flexOf(MonitorConfigurationState notifier) =>
        notifier.state.screenList.map((screen) => screen.flex).toList();

    final notifier = notifierFor(_configuration([]))
      ..addNewScreenConfiguration('a')
      ..addNewScreenConfiguration('b');
    notifier
      ..updateFlexForConfiguration(notifier.state.screenList.first, 70)
      ..updateFlexForConfiguration(notifier.state.screenList.last, 30)
      ..addNewScreenConfiguration('c');
    notifier
      ..updateFlexForConfiguration(notifier.state.screenList[1], 10)
      ..updateFlexForConfiguration(notifier.state.screenList.last, 50);
    final threeScreenSplit = flexOf(notifier);
    notifier.removeLastScreenConfiguration();

    expect(flexOf(notifier), [70, 30]);

    notifier.addNewScreenConfiguration('d');

    expect(flexOf(notifier), threeScreenSplit);
  });

  test('the saved splits survive a JSON round trip', () {
    final configuration = _configuration([_screen('a')]).copyWith(
      flexForScreenCount: {
        '2': [80, 20].lock,
      }.lock,
    );

    expect(
      MonitorConfiguration.fromJson(
        jsonDecode(jsonEncode(configuration.toJson())) as Map<String, dynamic>,
      ),
      configuration,
    );
  });

  test('adding a screen takes the first one no monitor shows', () {
    final container = twoMonitors(
      _configuration([_screen('a', flex: 100)]),
      _configuration([_screen('c', flex: 100)]),
      screenIds: {'a', 'c', 'b', 'd'}.lock,
    );

    container
        .read(monitorConfigurationStateProvider('DP-1').notifier)
        .addScreen();

    expect(screenIdsOf(container, 'DP-1'), ['a', 'b']);
    expect(screenIdsOf(container, 'HDMI-1'), ['c']);
  });

  test('adding a screen creates one when every screen is shown', () {
    final container = twoMonitors(
      _configuration([_screen('a', flex: 100)]),
      _configuration([_screen('c', flex: 100)]),
      screenIds: {'a', 'c'}.lock,
    );

    container
        .read(monitorConfigurationStateProvider('DP-1').notifier)
        .addScreen();

    final screenIds = screenIdsOf(container, 'DP-1');
    expect(screenIds, hasLength(2));
    expect(screenIds.last, isNot(anyOf('a', 'c')));
    expect(
      container.read(screenManagerProvider).screenIds,
      contains(screenIds.last),
    );
  });

  List<List<String>> slotsOf(
    ProviderContainer container,
    MonitorId monitorId,
  ) => [
    for (final slot
        in container
            .read(monitorConfigurationStateProvider(monitorId))
            .screenList)
      slot.shownScreenIds.toList(),
  ];

  MonitorConfigurationState dpOf(ProviderContainer container) =>
      container.read(monitorConfigurationStateProvider('DP-1').notifier);

  test('merging a hidden screen keeps the one in view', () {
    final container = twoMonitors(
      _configuration([_screen('a')]),
      _configuration([_screen('c')]),
    );
    dpOf(container).mergeScreen('b', targetScreenId: 'a');

    expect(slotsOf(container, 'DP-1'), [
      ['a', 'b'],
    ]);
    expect(dpOf(container).state.screenList.single.activeId, 'a');
  });

  test('merging the screen of another slot closes that slot', () {
    final container = twoMonitors(
      _configuration([_screen('a'), _screen('b')]),
      _configuration([_screen('c')]),
    );
    dpOf(container).mergeScreen('a', targetScreenId: 'b');

    expect(slotsOf(container, 'DP-1'), [
      ['b', 'a'],
    ]);
  });

  test('merging the only screen of another monitor gives it a free one', () {
    final container = twoMonitors(
      _configuration([_screen('a')]),
      _configuration([_screen('c')]),
      screenIds: {'a', 'c', 'd'}.lock,
    );
    dpOf(container).mergeScreen('c', targetScreenId: 'a');

    expect(slotsOf(container, 'DP-1'), [
      ['a', 'c'],
    ]);
    expect(slotsOf(container, 'HDMI-1'), [
      ['d'],
    ]);
  });

  test('taking the main screen out promotes the next one', () {
    final container = twoMonitors(
      _configuration([_screen('a')]),
      _configuration([_screen('c')]),
    );
    final notifier = dpOf(container)
      ..mergeScreen('b', targetScreenId: 'a')
      ..unmergeScreen('a');

    expect(slotsOf(container, 'DP-1'), [
      ['b'],
    ]);
    // The last screen of a slot stays.
    notifier.unmergeScreen('b');
    expect(slotsOf(container, 'DP-1'), [
      ['b'],
    ]);
  });

  test('replacing the screen in view keeps the ones merged with it', () {
    final container = twoMonitors(
      _configuration([_screen('a')]),
      _configuration([_screen('c')]),
    );
    final notifier = dpOf(container)
      ..mergeScreen('b', targetScreenId: 'a')
      ..setActiveScreen('b')
      ..showScreenInPlaceOf('b', 'c');

    expect(slotsOf(container, 'DP-1'), [
      ['a', 'c'],
    ]);
    expect(notifier.state.screenList.single.activeId, 'c');
    expect(slotsOf(container, 'HDMI-1'), [
      ['b'],
    ]);
  });

  test('removing a slot hides its screens, the merged ones included', () {
    final container = twoMonitors(
      _configuration([
        _screen('a', flex: 70),
        _screen('b', flex: 30).copyWith(mergedScreenIds: ['d'].lock),
      ]),
      _configuration([_screen('c')]),
      screenIds: {'a', 'b', 'c', 'd'}.lock,
    );
    dpOf(container).removeLastScreenConfiguration();

    expect(slotsOf(container, 'DP-1'), [
      ['a'],
    ]);
  });

  test('adding a slot takes the last merged screen out', () {
    final container = twoMonitors(
      _configuration([
        _screen('a').copyWith(mergedScreenIds: ['b'].lock),
      ]),
      _configuration([_screen('c')]),
      screenIds: {'a', 'b', 'c', 'd'}.lock,
    );
    dpOf(container).addScreen();

    expect(slotsOf(container, 'DP-1'), [
      ['a'],
      ['b'],
    ]);
  });

  group('each number of slots keeps its screens', () {
    late ProviderContainer container;
    late MonitorConfigurationState notifier;

    setUp(() {
      container = twoMonitors(
        _configuration([_screen('a', flex: 100)]),
        _configuration([_screen('x', flex: 100)]),
        screenIds: {'a', 'b', 'c', 'd', 'x'}.lock,
      );
      notifier = dpOf(container);
    });

    test('the one chosen comes back, with its size', () {
      notifier
        ..addScreen()
        ..showScreenInPlaceOf('b', 'd')
        ..updateFlexForConfiguration(notifier.state.screenList.first, 80)
        ..updateFlexForConfiguration(notifier.state.screenList.last, 20)
        ..removeLastScreenConfiguration();
      expect(screenIdsOf(container, 'DP-1'), ['a']);

      notifier.addScreen();
      expect(screenIdsOf(container, 'DP-1'), ['a', 'd']);
      expect(notifier.state.screenList.map((slot) => slot.flex), [80, 20]);
    });

    test('two and three slots differ', () {
      notifier
        ..addScreen()
        ..addScreen()
        ..showScreenInPlaceOf('a', 'd');
      expect(screenIdsOf(container, 'DP-1'), ['d', 'b', 'c']);

      notifier.removeLastScreenConfiguration();
      expect(screenIdsOf(container, 'DP-1'), ['a', 'b']);
      notifier.addScreen();
      expect(screenIdsOf(container, 'DP-1'), ['d', 'b', 'c']);
    });

    test('merged screens come back merged', () {
      notifier
        ..addScreen()
        ..mergeScreen('c', targetScreenId: 'b')
        ..removeLastScreenConfiguration()
        ..addScreen();
      expect(slotsOf(container, 'DP-1'), [
        ['a'],
        ['b', 'c'],
      ]);
    });

    test('a screen shown elsewhere meanwhile is replaced', () {
      notifier
        ..addScreen()
        ..showScreenInPlaceOf('b', 'd')
        ..removeLastScreenConfiguration();
      container
          .read(monitorConfigurationStateProvider('HDMI-1').notifier)
          .showScreenInPlaceOf('x', 'd');

      notifier.addScreen();
      expect(screenIdsOf(container, 'DP-1'), ['a', 'b']);
      expect(screenIdsOf(container, 'HDMI-1'), ['d']);

      // The choice stands: free again, the screen is back.
      notifier.removeLastScreenConfiguration();
      container
          .read(monitorConfigurationStateProvider('HDMI-1').notifier)
          .showScreenInPlaceOf('d', 'x');
      notifier.addScreen();
      expect(screenIdsOf(container, 'DP-1'), ['a', 'd']);
    });

    test('a screen deleted meanwhile is replaced', () {
      notifier
        ..addScreen()
        ..showScreenInPlaceOf('b', 'd')
        ..removeLastScreenConfiguration();
      (container.read(screenManagerProvider.notifier) as _FakeScreenManager)
          .forget('d');

      notifier.addScreen();
      expect(screenIdsOf(container, 'DP-1'), ['a', 'b']);
    });

    test('a screen going back to its monitor does not change the choice', () {
      notifier
        ..addScreen()
        ..showScreenInPlaceOf('b', 'd')
        ..removeScreenConfiguration('d');
      expect(screenIdsOf(container, 'DP-1'), ['a']);

      notifier.addScreen();
      expect(screenIdsOf(container, 'DP-1'), ['a', 'd']);
    });

    test('the layouts survive a JSON round trip', () {
      notifier
        ..addScreen()
        ..showScreenInPlaceOf('b', 'd');
      final configuration = notifier.state;
      expect(configuration.layoutForScreenCount.keys, ['1', '2']);
      expect(
        MonitorConfiguration.fromJson(
          jsonDecode(jsonEncode(configuration.toJson()))
              as Map<String, dynamic>,
        ),
        configuration,
      );
    });
  });

  test('a merged slot survives a JSON round trip, an older one loads', () {
    final configuration = _configuration([
      _screen('a').copyWith(mergedScreenIds: ['b'].lock, activeScreenId: 'b'),
    ]);
    expect(
      MonitorConfiguration.fromJson(
        jsonDecode(jsonEncode(configuration.toJson())) as Map<String, dynamic>,
      ),
      configuration,
    );
    expect(
      ScreenConfiguration.fromJson(const {'flex': 50, 'screenId': 'a'}),
      _screen('a'),
    );
  });
}
