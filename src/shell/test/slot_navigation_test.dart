import 'dart:convert';
import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide Notification;
import 'package:shell/capture/provider/recording_workspaces.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/model/monitor_configuration.serializable.dart';
import 'package:shell/monitor/model/screen_configuration.serializable.dart';
import 'package:shell/monitor/provider/active_monitor_ids.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/notification/model/notification.serializable.dart';
import 'package:shell/notification/provider/notification_routing.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/model/screen_manager_state.serializable.dart';
import 'package:shell/screen/provider/focused_screen.dart';
import 'package:shell/screen/provider/pointer_screen.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/screen/provider/screen_slot.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/screen/provider/slot_navigation.dart';
import 'package:shell/screen/provider/workspace_display_mode.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/screen/widget/workspace_list.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/theme/provider/theme.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

class _FixedLayout extends MonitorConfigurationState {
  @override
  MonitorConfiguration build(MonitorId monitorId) => MonitorConfiguration(
    displayMode: ScreenDisplayMode.splitHorizontal,
    screenList: [
      ScreenConfiguration(
        flex: 100,
        screenId: 'a',
        mergedScreenIds: ['b'].lock,
      ),
    ].lock,
  );
}

class _FixedScreens extends ScreenManager {
  @override
  ScreenManagerState build() =>
      ScreenManagerState(screenIds: {'a', 'b', 'hidden'}.lock);
}

class _Focus extends FocusedScreen {
  @override
  ScreenId? build() => 'a';

  @override
  void setFocusedScreen(ScreenId? screenId) => state = screenId;
}

void main() {
  late Directory directory;
  late ProviderContainer container;

  void write(String key, Map<String, dynamic> data) =>
      File('${directory.path}/$key.json').writeAsStringSync(jsonEncode(data));

  /// A screen of one workspace per entry of [workspaces], with its windows,
  /// named `<screen><index>`, and the blank one.
  void writeScreen(ScreenId id, List<List<String>> workspaces) {
    final all = [...workspaces, <String>[]];
    for (final (index, windows) in all.indexed) {
      write('workspace_$id$index', {
        'workspaceId': '$id$index',
        'tileableWindowList': [
          for (final window in windows)
            {'uuid': window, 'runtimeType': 'persistent'},
        ],
        'selectedIndex': 0,
        'visibleLength': 1,
      });
      for (final window in windows) {
        write('persistent_window_$window', {
          'windowId': {'uuid': window, 'runtimeType': 'persistent'},
          'properties': {'appId': 'firefox'},
          'metaWindowId': null,
          'isWaitingForSurface': false,
          'displayMode': 'maximized',
          'customExec': null,
          'pid': null,
        });
      }
    }
    write('screen_$id', {
      'screenId': id,
      'workspaceList': [for (var i = 0; i < all.length; i++) '$id$i'],
      'selectedIndex': 0,
    });
  }

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('veshell_slot_');
    writeScreen('a', [
      ['w1'],
    ]);
    writeScreen('b', [
      ['w2'],
    ]);
    container = ProviderContainer(
      overrides: [
        persistenceDirectoryProvider.overrideWithValue(directory),
        activeMonitorIdsProvider.overrideWithValue({'DP-1'}.lock),
        monitorConfigurationStateProvider(
          'DP-1',
        ).overrideWith(_FixedLayout.new),
        screenManagerProvider.overrideWith(_FixedScreens.new),
        focusedScreenProvider.overrideWith(_Focus.new),
        currentWorkspaceDisplayModeProvider.overrideWithValue(
          WorkspaceDisplayMode.category,
        ),
        unreadNotificationsForWorkspaceProvider.overrideWith(
          (_, _) => const IListConst<Notification>([]),
        ),
        recordingWorkspacesProvider.overrideWithValue(
          const ISetConst<WorkspaceId>({}),
        ),
      ],
    );
    await container.read(persistentStorageStateProvider.future);
    for (final screenId in ['a', 'b']) {
      for (final workspaceId
          in container.read(screenStateProvider(screenId)).workspaceList) {
        for (final windowId
            in container
                .read(workspaceStateProvider(workspaceId))
                .applicationTiles) {
          container
              .read(windowWorkspaceMapProvider.notifier)
              .set(windowId, workspaceId);
        }
      }
    }
  });

  tearDown(() {
    container.dispose();
    directory.deleteSync(recursive: true);
  });

  /// The screen in view, and the windows of each workspace of each screen.
  ScreenId inView() => container.read(activeScreenIdProvider('a'));
  List<String> selectedWindows() {
    final screen = container.read(screenStateProvider(inView()));
    return [
      for (final window
          in container
              .read(
                workspaceStateProvider(
                  screen.workspaceList[screen.selectedIndex],
                ),
              )
              .applicationTiles)
        window.uuid,
    ];
  }

  List<List<String>> rowsOf(ScreenId screenId) => [
    for (final workspaceId
        in container.read(screenStateProvider(screenId)).workspaceList)
      [
        for (final ApplicationTileId window
            in container
                .read(workspaceStateProvider(workspaceId))
                .applicationTiles)
          window.uuid,
      ],
  ];

  test('steps go through the merged screens as one list', () {
    final navigation = container.read(slotNavigationProvider)
      ..selectAdjacentWorkspace('a', 1);
    expect(inView(), 'a');
    expect(selectedWindows(), isEmpty);

    navigation.selectAdjacentWorkspace('a', 1);
    expect(inView(), 'b');
    expect(selectedWindows(), ['w2']);
    expect(container.read(focusedScreenProvider), 'b');

    // The screen given is the one in view before: the step starts from b.
    navigation
      ..selectAdjacentWorkspace('a', 1)
      ..selectAdjacentWorkspace('a', 1);
    expect(inView(), 'b');
    expect(selectedWindows(), isEmpty);

    navigation
      ..selectAdjacentWorkspace('b', -1)
      ..selectAdjacentWorkspace('b', -1);
    expect(inView(), 'a');
    expect(selectedWindows(), isEmpty);
  });

  test('the screen under the pointer is the one in view', () {
    container.read(pointerScreenProvider.notifier).set('a');
    container.read(slotNavigationProvider).activate('b');
    expect(container.read(placementScreenProvider), 'b');
  });

  test('scrolling a slot without the keyboard does not take it', () {
    container.read(focusedScreenProvider.notifier).setFocusedScreen('hidden');
    container.read(slotNavigationProvider).activate('b');
    expect(inView(), 'b');
    expect(container.read(focusedScreenProvider), 'hidden');
  });

  test('a tile crosses to the next screen and back', () async {
    final navigation = container.read(slotNavigationProvider)
      ..moveSelectedTileableToWorkspace('a', 1);
    await pumpEventQueue();
    expect(inView(), 'b');
    expect(selectedWindows(), ['w1']);
    expect(rowsOf('a'), [<String>[]]);
    expect(rowsOf('b'), [
      ['w1'],
      ['w2'],
      <String>[],
    ]);

    navigation.moveSelectedTileableToWorkspace('b', -1);
    await pumpEventQueue();
    expect(inView(), 'a');
    expect(selectedWindows(), ['w1']);
    expect(rowsOf('a'), [
      ['w1'],
      <String>[],
    ]);
    expect(rowsOf('b'), [
      ['w2'],
      <String>[],
    ]);
  });

  Future<void> pumpPanel(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: panelSize,
                height: 500,
                child: Consumer(
                  builder: (context, ref, _) => CurrentScreenId(
                    screenId: ref.watch(activeScreenIdProvider('a')),
                    child: const WorkspaceListView(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The panel: a0, its blank, b0, its blank.
  const secondBatchCenter = Offset(panelSize / 2, 2.5 * panelSize);

  testWidgets('a workspace dragged into the other batch changes screen', (
    tester,
  ) async {
    await pumpPanel(tester);
    final gesture = await tester.startGesture(
      const Offset(panelSize / 2, panelSize / 2),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveTo(secondBatchCenter - const Offset(0, 10));
    await tester.pump();
    await gesture.moveTo(secondBatchCenter - const Offset(0, 12));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(rowsOf('a'), [<String>[]]);
    expect(rowsOf('b'), [
      ['w1'],
      ['w2'],
      <String>[],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a merged workspace comes into view, and its screen can leave', (
    tester,
  ) async {
    await pumpPanel(tester);
    await tester.tapAt(secondBatchCenter);
    await tester.pumpAndSettle();
    expect(inView(), 'b');

    container
        .read(monitorConfigurationStateProvider('DP-1').notifier)
        .unmergeScreen('b');
    await tester.pumpAndSettle();
    expect(inView(), 'a');
    expect(tester.takeException(), isNull);
  });
}
