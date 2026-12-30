import 'dart:convert';
import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_drawer.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/platform/model/event/platform_event.serializable.dart';
import 'package:shell/platform/model/request/platform_request.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/util/file.dart';
import 'package:shell/systemd/provider/session_guard.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_set_for_window.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/model/launch_options.serializable.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/application_launcher.dart';

const _tile = ApplicationTileId('a');
const _window = 'meta-1';

class _FakeAppLaunch extends AppLaunch {
  /// Whether the application launched for a tile is still running.
  bool live = false;

  @override
  void build() {}

  @override
  void cancelPendingLaunch(WindowId windowId) {}

  @override
  bool hasLiveLaunch(WindowId windowId) => live;
}

/// Swallows what the tiles ask of the compositor.
class _FakePlatformManager extends PlatformManager {
  @override
  Stream<PlatformEvent> build() => const Stream.empty();

  @override
  Future<void> request(PlatformRequest request) async {}
}

class _FakeMetaWindow extends MetaWindowState {
  @override
  bool closeRequested = false;

  @override
  MetaWindow build(String id) => MetaWindow(
    id: id,
    pid: 1,
    mapped: true,
    surfaceId: 0,
    needDecoration: true,
    gameModeActivated: false,
    scaleRatio: 1,
  );
}

/// The tile is in the workspace, which no screen holds here.
class _WorkspaceMap extends WindowWorkspaceMap {
  @override
  IMap<WindowId, WorkspaceId> build() =>
      <WindowId, WorkspaceId>{_tile: 'ws'}.lock;
}

LocalizedDesktopEntry _entry(String id) => LocalizedDesktopEntry(
  desktopEntry: DesktopEntry(entries: const {}, id: id),
  entries: {DesktopEntryKey.name.string: id},
);

void main() {
  late Directory directory;
  late _FakeAppLaunch appLaunch;
  late _FakeMetaWindow metaWindow;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('veshell_tile_options_');
    appLaunch = _FakeAppLaunch();
    metaWindow = _FakeMetaWindow();
  });
  tearDown(() => directory.deleteSync(recursive: true));

  void write(String key, Map<String, dynamic> data) =>
      File('${directory.path}/$key.json').writeAsStringSync(jsonEncode(data));

  void writeTile(String id, {bool? persistent}) =>
      write('persistent_window_$id', {
        'windowId': {'uuid': id, 'runtimeType': 'persistent'},
        'properties': {'appId': 'foot', 'title': id},
        'displayMode': 'maximized',
        'persistent': ?persistent,
      });

  void writeWorkspace(
    List<String> tiles, {
    int selectedIndex = 0,
    int firstVisibleIndex = 0,
  }) => write('workspace_ws', {
    'workspaceId': 'ws',
    'tileableWindowList': [
      for (final id in tiles) {'uuid': id, 'runtimeType': 'persistent'},
    ],
    'selectedIndex': selectedIndex,
    'visibleLength': 1,
    'firstVisibleIndex': firstVisibleIndex,
  });

  void writeManager(List<String> tiles) => write('WindowManager', {
    'windows': [
      for (final id in tiles) {'uuid': id, 'runtimeType': 'persistent'},
    ],
  });

  Future<ProviderContainer> start() async {
    final container = ProviderContainer(
      overrides: [
        persistenceDirectoryProvider.overrideWithValue(directory),
        prepareForShutdownSignalsProvider.overrideWith(
          (ref) => const Stream<bool>.empty(),
        ),
        appLaunchProvider.overrideWith(() => appLaunch),
        platformManagerProvider.overrideWith(_FakePlatformManager.new),
        windowWorkspaceMapProvider.overrideWith(_WorkspaceMap.new),
        metaWindowStateProvider(_window).overrideWith(() => metaWindow),
      ],
    );
    addTearDown(() async {
      await flushPendingWrites();
      container.dispose();
      await flushPendingWrites();
    });
    await container.read(persistentStorageStateProvider.future);
    container.listen(sessionGuardProvider, (_, _) {});
    return container;
  }

  group('once its application closes', () {
    late ProviderContainer container;

    Future<ApplicationTileState> open({required bool persistent}) async {
      // Only a persistent tile is restored: it is made otherwise after.
      writeTile('a');
      writeWorkspace(['a']);
      container = await start();
      container.listen(workspaceStateProvider('ws'), (_, _) {});
      final tile = container.read(applicationTileStateProvider(_tile).notifier)
        ..setPersistent(persistent: persistent)
        ..addMetaWindow(_window);
      return tile;
    }

    List<ApplicationTileId> tiles() => container
        .read(workspaceStateProvider('ws'))
        .applicationTiles
        .unlockView;

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 20));

    test('a persistent tile stays', () async {
      final tile = await open(persistent: true);
      tile.onMetaWindowRemoved(_window);
      await settle();
      expect(tiles(), [_tile]);
    });

    test('another leaves', () async {
      final tile = await open(persistent: false);
      tile.onMetaWindowRemoved(_window);
      await settle();
      expect(tiles(), isEmpty);
    });

    test('another stays while its launch may show another window', () async {
      appLaunch.live = true;
      final tile = await open(persistent: false);
      tile.onMetaWindowRemoved(_window);
      await settle();
      expect(tiles(), [_tile]);
    });

    test('another leaves when the shell asked, launch over or not', () async {
      appLaunch.live = true;
      metaWindow.closeRequested = true;
      final tile = await open(persistent: false);
      tile.onMetaWindowRemoved(_window);
      await settle();
      expect(tiles(), isEmpty);
    });

    test('another waits for its last dialog', () async {
      final tile = await open(persistent: false);
      const dialog = DialogWindowId('d');
      final dialogs = container.read(dialogSetForWindowProvider(_tile).notifier)
        ..add(dialog);
      tile.onMetaWindowRemoved(_window);
      await settle();
      expect(tiles(), [_tile]);

      dialogs.remove(dialog);
      await settle();
      expect(tiles(), isEmpty);
    });

    test('one made persistent meanwhile stays', () async {
      final tile = await open(persistent: false);
      tile
        ..onMetaWindowRemoved(_window)
        ..setPersistent(persistent: true);
      await settle();
      expect(tiles(), [_tile]);
    });

    test('nothing leaves while the session ends', () async {
      final tile = await open(persistent: false);
      await container.read(sessionGuardProvider.notifier).beginLeaving();
      tile.onMetaWindowRemoved(_window);
      await settle();
      expect(tiles(), [_tile]);
    });

    test('a failed launch dismissed takes its tile with it', () async {
      final tile = await open(persistent: false);
      tile
        ..removeMetaWindow(_window)
        ..dismissFailedLaunch();
      await settle();
      expect(tiles(), isEmpty);
    });
  });

  group('the next session', () {
    Future<Workspace> restore({
      required int selectedIndex,
      int firstVisibleIndex = 0,
      bool managerFirst = true,
    }) async {
      writeTile('a', persistent: false);
      writeTile('b');
      writeTile('c', persistent: false);
      writeWorkspace(
        ['a', 'b', 'c'],
        selectedIndex: selectedIndex,
        firstVisibleIndex: firstVisibleIndex,
      );
      writeManager(['a', 'b', 'c']);
      final container = await start();
      if (managerFirst) container.read(windowManagerProvider);
      container.listen(workspaceStateProvider('ws'), (_, _) {});
      final workspace = container.read(workspaceStateProvider('ws'));
      expect(container.read(windowManagerProvider).windows, {
        const ApplicationTileId('b'),
      });
      await flushPendingWrites();
      return workspace;
    }

    test('has the persistent tiles only', () async {
      final workspace = await restore(selectedIndex: 1, firstVisibleIndex: 1);
      expect(workspace.applicationTiles, [const ApplicationTileId('b')]);
      expect(workspace.selectedIndex, 0);
      expect(workspace.firstVisibleIndex, 0);
      expect(
        File('${directory.path}/persistent_window_a.json').existsSync(),
        isFalse,
      );
      expect(
        File('${directory.path}/persistent_window_b.json').existsSync(),
        isTrue,
      );
    });

    test('has them whichever is restored first', () async {
      final workspace = await restore(selectedIndex: 1, managerFirst: false);
      expect(workspace.applicationTiles, [const ApplicationTileId('b')]);
    });

    test('keeps the launcher selected', () async {
      final workspace = await restore(selectedIndex: 3);
      expect(workspace.selectedIndex, 1);
    });
  });

  group('launch options', () {
    test('are kept with the workspace', () async {
      writeWorkspace([]);
      final container = await start();
      const options = LaunchOptions(
        displayMode: DisplayMode.floating,
        persistent: false,
      );
      expect(
        container.read(workspaceStateProvider('ws')).launchOptions,
        const LaunchOptions(),
      );
      container
          .read(workspaceStateProvider('ws').notifier)
          .setLaunchOptions(options);
      await flushPendingWrites();

      final next = await start();
      expect(next.read(workspaceStateProvider('ws')).launchOptions, options);
    });

    test('are copied to the tile launched', () async {
      final container = await start();
      final id = container
          .read(windowManagerProvider.notifier)
          .createApplicationTileForDesktopEntry(
            _entry('foot'),
            options: const LaunchOptions(
              displayMode: DisplayMode.game,
              persistent: false,
            ),
          );
      final tile = container.read(applicationTileStateProvider(id));
      expect(tile.displayMode, DisplayMode.game);
      expect(tile.persistent, isFalse);
    });

    testWidgets('are set from the launcher, which keeps the keyboard', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          browserBookmarksProvider.overrideWithValue(const []),
          workspaceStateProvider('ws').overrideWith(_LauncherWorkspace.new),
          appDrawerFilteredDesktopEntriesProvider(
            '',
          ).overrideWith((ref) => const AsyncData([])),
        ],
      );
      addTearDown(container.dispose);
      LaunchOptions options() =>
          container.read(workspaceStateProvider('ws')).launchOptions;

      Future<void> pump(double width) async {
        await tester.binding.setSurfaceSize(Size(width, 600));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: ApplicationLauncherTileable(
                  workspaceId: 'ws',
                  isSelected: true,
                  onSelect: (_) => _tile,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      addTearDown(() => tester.binding.setSurfaceSize(null));
      bool fieldHasFocus() =>
          tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus;

      await pump(1200);
      final field = find.byType(TextField);
      final persistent = find.byKey(const ValueKey('launchPersistent'));
      expect(
        tester.getCenter(persistent).dy,
        moreOrLessEquals(tester.getCenter(field).dy, epsilon: 1),
      );
      expect(find.text('Maximized'), findsOneWidget);

      final floating = find.byTooltip('Floating');
      final closed = tester.getSize(floating).width;
      await tester.tap(floating);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      // One name folds as the other opens.
      final opening = tester.getSize(floating).width;
      expect(opening, greaterThan(closed));
      expect(find.text('Maximized'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.getSize(floating).width, greaterThan(opening));
      expect(options().displayMode, DisplayMode.floating);
      expect(find.text('Maximized'), findsNothing);
      expect(find.text('Floating'), findsOneWidget);

      await tester.tap(persistent);
      await tester.pumpAndSettle();
      expect(options().persistent, isFalse);
      expect(
        find.byTooltip('Persistent – The tile goes when it is closed'),
        findsOneWidget,
      );
      expect(fieldHasFocus(), isTrue);

      // Pointed at, a click changes what its tooltip says without closing it.
      const goes = 'Persistent – The tile goes when it is closed';
      const stays = 'Persistent – The tile stays when it is closed';
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(persistent));
      await mouse.moveTo(tester.getCenter(persistent) + const Offset(1, 0));
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
      expect(find.text(goes), findsOneWidget);
      await mouse.down(tester.getCenter(persistent));
      await mouse.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
      expect(options().persistent, isTrue);
      expect(find.text(goes), findsNothing);
      expect(find.text(stays), findsOneWidget);
      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
      expect(find.text(stays), findsNothing);
      await mouse.removePointer();

      // Below the field in a narrow tile, down to the narrowest.
      for (final width in [700.0, 320.0, 240.0]) {
        await pump(width);
        expect(
          tester.getTopLeft(persistent).dy,
          greaterThan(tester.getBottomLeft(field).dy),
        );
        // Nor does it overflow while a mode takes the place of another.
        for (final mode in ['Maximized', 'Floating']) {
          await tester.tap(find.byTooltip(mode));
          for (var i = 0; i < 12; i++) {
            await tester.pump(const Duration(milliseconds: 20));
            expect(tester.takeException(), isNull, reason: '$width, $i');
          }
        }
        expect(fieldHasFocus(), isTrue);
      }
    });
  });
}

/// The launcher's workspace, without persisted storage.
class _LauncherWorkspace extends WorkspaceState {
  @override
  Workspace build(WorkspaceId workspaceId) {
    ref.keepAlive();
    return Workspace(
      workspaceId: workspaceId,
      applicationTiles: const IListConst([]),
      selectedIndex: 0,
      visibleLength: 1,
    );
  }
}
