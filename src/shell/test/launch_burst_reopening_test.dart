import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/systemd/provider/session_guard.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/launch_burst_timing.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_manager_state.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/window_manager/launch_burst_timing_state.dart';
import 'package:shell/window/provider/window_manager/launch_events.dart';
import 'package:shell/window/provider/window_manager/matching_engine.dart';
import 'package:shell/window/provider/window_manager/title_reassociation.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/window/provider/window_manager/windows_available_for_matching.dart';

const _pageOne = 'Restored page one - Browser';
const _pageTwo = 'Another document two - Browser';
const _pageThree = 'Yet something else, three - Browser';

const _tileOne = ApplicationTileId('tile-one');
const _tileTwo = ApplicationTileId('tile-two');
const _tileThree = ApplicationTileId('tile-three');

/// Past the shortest settle, and short of any longer one.
const _pastShortestSettle = Duration(milliseconds: 300);

class _FakeAppLaunch extends AppLaunch {
  @override
  void build() {}

  @override
  WindowId? windowForPid(int pid) => null;
}

class _FakeWindowManager extends WindowManager {
  _FakeWindowManager(this.initial);

  final Set<WindowId> initial;

  /// The windows made dialogs, and of which tile.
  final dialogs = <MetaWindowId, WindowId>{};

  @override
  WindowManagerState build() => WindowManagerState(windows: initial.toISet());

  @override
  DialogWindowId createDialogWindowForMetaWindow(
    MetaWindowId metaWindowId,
    WindowId ownerWindowId,
  ) {
    dialogs[metaWindowId] = ownerWindowId;
    return DialogWindowId('dialog-$metaWindowId');
  }
}

class _FixedMetaWindowState extends MetaWindowState {
  _FixedMetaWindowState(this._window);
  final MetaWindow _window;

  @override
  MetaWindow build(String id) => _window;

  void showTitle(String title) => state = state.copyWith(title: title);
}

class _TestTileState extends ApplicationTileState {
  _TestTileState(this.initial);
  final ApplicationTile initial;
  int launches = 0;

  @override
  ApplicationTile build(ApplicationTileId windowId) => initial;

  @override
  Future<Process?> launchSelf() async {
    launches++;
    return null;
  }
}

class _FakeTiming extends LaunchBurstTimingState {
  _FakeTiming(this.initial);
  final LaunchBurstTiming initial;

  @override
  LaunchBurstTiming build() => initial;
}

MetaWindow _window(
  String id,
  String title, {
  int pid = 1,
  bool isFixedSized = false,
}) => MetaWindow(
  id: id,
  pid: pid,
  mapped: true,
  surfaceId: 0,
  needDecoration: false,
  gameModeActivated: false,
  scaleRatio: 1,
  appId: 'browser',
  title: title,
  isFixedSized: isFixedSized,
);

ApplicationTile _tile(ApplicationTileId id, String title) => ApplicationTile(
  windowId: id,
  properties: WindowProperties(appId: 'browser', title: title),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The tiles tell the compositor about the windows they show.
  const platform = MethodChannel('platform', JSONMethodCodec());
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(platform, (_) async => null),
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(platform, null),
  );

  late ProviderContainer container;
  late _FakeWindowManager windowManager;

  /// The first [tileCount] tiles, and the windows the application will open.
  void setUpTiles(
    List<MetaWindow> windows, {
    int tileCount = 2,
    LaunchBurstTiming timing = const LaunchBurstTiming(),
  }) {
    final tiles = {
      for (final (id, title) in [
        (_tileOne, _pageOne),
        (_tileTwo, _pageTwo),
        (_tileThree, _pageThree),
      ].take(tileCount))
        id: _tile(id, title),
    };
    windowManager = _FakeWindowManager(tiles.keys.toSet());
    container = ProviderContainer(
      overrides: [
        appLaunchProvider.overrideWith(_FakeAppLaunch.new),
        windowManagerProvider.overrideWith(() => windowManager),
        launchBurstTimingStateProvider.overrideWith(() => _FakeTiming(timing)),
        prepareForShutdownSignalsProvider.overrideWith(
          (ref) => const Stream<bool>.empty(),
        ),
        windowsAvailableForMatchingProvider.overrideWithValue([...tiles.keys]),
        for (final window in windows)
          metaWindowStateProvider(
            window.id,
          ).overrideWith(() => _FixedMetaWindowState(window)),
        for (final MapEntry(:key, :value) in tiles.entries)
          applicationTileStateProvider(
            key,
          ).overrideWith(() => _TestTileState(value)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(sessionGuardProvider, (_, _) {});
    for (final MapEntry(:key, :value) in tiles.entries) {
      final notifier = container.read(
        applicationTileStateProvider(key).notifier,
      )..initialize(value);
      addTearDown(notifier.dispose);
    }
  }

  ApplicationTileState tile(ApplicationTileId id) =>
      container.read(applicationTileStateProvider(id).notifier);

  String? shownBy(ApplicationTileId id) =>
      container.read(applicationTileStateProvider(id)).metaWindowId;

  WindowId? reopenFor(MetaWindowId id) =>
      container.read(matchingEngineProvider.notifier).reopenLaunchBurstFor(id);

  Future<void> settle() => Future<void>.delayed(_pastShortestSettle);

  test('a late window goes to its empty tile', () async {
    setUpTiles([_window('two', _pageTwo), _window('one', _pageOne)]);
    tile(_tileTwo)
      ..waitForSurface(null)
      ..addMetaWindow('two');
    await settle();
    expect(tile(_tileTwo).isGatheringLaunch, isFalse);

    expect(reopenFor('one'), _tileTwo);
    expect(tile(_tileTwo).isGatheringLaunch, isTrue);
    expect(shownBy(_tileTwo), 'two', reason: 'the window in view stays');
    await settle();

    expect(shownBy(_tileTwo), 'two');
    expect(shownBy(_tileOne), 'one');
    expect(windowManager.dialogs, isEmpty);
  });

  test('a better match that comes late takes the clicked tile back', () async {
    setUpTiles([_window('three', _pageThree), _window('one', _pageOne)]);
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('three');
    await settle();
    expect(shownBy(_tileOne), 'three');

    reopenFor('one');
    await settle();

    expect(shownBy(_tileOne), 'one');
    expect(shownBy(_tileTwo), 'three');
    expect(windowManager.dialogs, isEmpty);
  });

  test('a better match that comes late takes another tile back', () async {
    setUpTiles([
      _window('one', _pageOne),
      _window('three', _pageThree),
      _window('two', _pageTwo),
    ]);
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one')
      ..addMetaWindow('three');
    await settle();
    expect(shownBy(_tileTwo), 'three');

    reopenFor('two');
    // The burst settles, then each tile the replaced window goes through.
    await settle();
    await settle();
    await settle();

    expect(shownBy(_tileOne), 'one');
    expect(shownBy(_tileTwo), 'two');
    expect(windowManager.dialogs.keys, ['three']);
  });

  test('a window too many becomes a dialog', () async {
    setUpTiles([
      _window('one', _pageOne),
      _window('two', _pageTwo),
      _window('new', 'Browser'),
    ]);
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one')
      ..addMetaWindow('two');
    await settle();

    reopenFor('new');
    await settle();

    expect(shownBy(_tileOne), 'one');
    expect(shownBy(_tileTwo), 'two');
    expect(windowManager.dialogs, {'new': _tileOne});
  });

  test('only a window of the same launch, without a dialog hint, and with '
      'another tile, reopens the burst', () async {
    final windows = [
      _window('one', _pageOne),
      _window('fixed', _pageTwo, isFixedSized: true),
      _window('other-process', _pageTwo, pid: 2),
      _window('two', _pageTwo),
    ];
    setUpTiles(windows);
    expect(reopenFor('two'), isNull, reason: 'nothing was launched');
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one');
    expect(reopenFor('two'), isNull, reason: 'the burst is still gathering');
    await settle();
    expect(reopenFor('fixed'), isNull);
    expect(reopenFor('other-process'), isNull);
    expect(reopenFor('two'), _tileOne);

    setUpTiles(windows, tileCount: 1);
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one');
    await settle();
    expect(reopenFor('two'), isNull, reason: 'it could only be a dialog');
  });

  group('a clicked tile whose windows all went to others', () {
    Future<_TestTileState> launchAndLoseAll() async {
      setUpTiles([
        _window('two', _pageTwo),
        _window('three', _pageThree),
        _window('one', _pageOne),
      ], tileCount: 3);
      final clicked = tile(_tileOne) as _TestTileState
        ..waitForSurface(null)
        ..addMetaWindow('two')
        ..addMetaWindow('three');
      await settle();
      expect(shownBy(_tileOne), isNull);
      expect(shownBy(_tileTwo), 'two');
      expect(shownBy(_tileThree), 'three');
      expect(clicked.launches, 0);
      return clicked;
    }

    test('gets its late window, without another launch', () async {
      final clicked = await launchAndLoseAll();
      expect(clicked.isGatheringLaunch, isTrue);
      clicked.addMetaWindow('one');
      await settle();
      expect(shownBy(_tileOne), 'one');
      await Future<void>.delayed(const Duration(milliseconds: 1600));
      expect(clicked.launches, 0);
    });

    test('launches again when none comes', () async {
      final clicked = await launchAndLoseAll();
      await Future<void>.delayed(const Duration(milliseconds: 1600));
      expect(clicked.launches, 1);
    });
  });

  test('a window closed while the burst gathers is not opened again', () async {
    setUpTiles([_window('one', _pageOne)]);
    final clicked = tile(_tileOne) as _TestTileState
      ..waitForSurface(null)
      ..addMetaWindow('one')
      ..onMetaWindowRemoved('one');
    // Past the wait for the window after a splash, and the one for a late one.
    await Future<void>.delayed(const Duration(milliseconds: 4000));
    expect(clicked.isGatheringLaunch, isFalse);
    expect(clicked.launches, 0);
  });

  test('a late window leaves the earlier ones free to find their tile once '
      'titled', () async {
    setUpTiles([
      _window('a', 'Browser'),
      _window('b', 'Browser'),
      _window('c', 'Browser'),
    ], tileCount: 3);
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('a')
      ..addMetaWindow('b');
    await settle();
    reopenFor('c');
    await settle();

    final pending = container.read(titleReassociationProvider.notifier);
    for (final id in ['a', 'b', 'c']) {
      expect(pending.pendingTilesFor(id), {_tileOne, _tileTwo, _tileThree});
    }
  });

  test('a tile whose window closed still stands for it after a late '
      'window', () async {
    setUpTiles([
      _window('one', _pageOne),
      _window('other', 'Qwk zjv 0123'),
      _window('three', _pageThree),
    ], tileCount: 3);
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one')
      ..addMetaWindow('other');
    await settle();
    expect(shownBy(_tileTwo), 'other');
    tile(_tileTwo).onMetaWindowRemoved('other');

    reopenFor('three');
    await settle();

    expect(shownBy(_tileThree), 'three');
    expect(tile(_tileTwo).getMatchingInfo().title, 'Qwk zjv 0123');
  });

  test('a launch is measured until its reopened burst settles', () async {
    setUpTiles(
      [_window('one', _pageOne), _window('new', 'Browser')],
      timing: const LaunchBurstTiming().withGap(
        'browser',
        const Duration(milliseconds: 1000),
        alreadyRunning: false,
      ),
    );
    final events = container.read(launchEventsProvider);
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one');
    // Settles after 1500 ms; the measure would end 3000 ms later.
    await Future<void>.delayed(const Duration(milliseconds: 4200));
    reopenFor('new');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(tile(_tileOne).isGatheringLaunch, isTrue);
    expect(events.take(_tileOne), hasLength(2));
  });

  test('a title that keeps changing does not keep the burst open', () async {
    setUpTiles([_window('one', _pageOne), _window('two', _pageTwo)]);
    final window =
        container.read(metaWindowStateProvider('one').notifier)
            as _FixedMetaWindowState;
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one')
      ..addMetaWindow('two');
    for (var tick = 0; tick < 17; tick++) {
      if (tick == 10) {
        expect(tile(_tileOne).isGatheringLaunch, isTrue);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      window.showTitle('$_pageOne ($tick)');
    }
    expect(tile(_tileOne).isGatheringLaunch, isFalse);
    expect(shownBy(_tileTwo), 'two');
  });

  test('a launch without a window does not decide the wait of the '
      'next one', () async {
    setUpTiles(
      [_window('two', _pageTwo), _window('one', _pageOne)],
      timing: const LaunchBurstTiming().withGap(
        'browser',
        const Duration(milliseconds: 400),
        alreadyRunning: true,
      ),
    );
    // Nothing came of it, and the application is opened from another tile.
    tile(_tileOne).waitForSurface(null);
    tile(_tileTwo).addMetaWindow('two');

    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one');
    await settle();
    expect(tile(_tileOne).isGatheringLaunch, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(tile(_tileOne).isGatheringLaunch, isFalse);
  });

  test('a launch waits as long as the previous ones taught', () async {
    setUpTiles(
      [_window('one', _pageOne)],
      timing: const LaunchBurstTiming().withGap(
        'browser',
        const Duration(milliseconds: 400),
        alreadyRunning: false,
      ),
    );
    tile(_tileOne)
      ..waitForSurface(null)
      ..addMetaWindow('one');
    await settle();
    expect(tile(_tileOne).isGatheringLaunch, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(tile(_tileOne).isGatheringLaunch, isFalse);

    // The application shows a window now: its next launch has no history.
    tile(_tileTwo)
      ..waitForSurface(null)
      ..addMetaWindow('one');
    await settle();
    expect(tile(_tileTwo).isGatheringLaunch, isFalse);
  });
}
