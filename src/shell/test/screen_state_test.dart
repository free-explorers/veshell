import 'dart:convert';
import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/util/file.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/workspace/model/launch_options.serializable.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

/// Restoring a screen must preserve the "empty workspace at the end" invariant.
///
/// The trailing workspace is the slot that creates the next workspace. It can
/// be absent from the persisted list when the previous session ended with
/// windows in what was the last workspace, and the workspace listener only
/// appends a new blank one after a later change. The restore path has to
/// normalize the list before the UI builds.
void main() {
  const screenId = 'screen-a';
  const populatedWorkspaceId = 'workspace-populated';

  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('veshell_screen_state_');
  });

  tearDown(() {
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });

  void writeJson(String key, Map<String, dynamic> data) {
    File('${directory.path}/$key.json').writeAsStringSync(jsonEncode(data));
  }

  void writeWindow(String id) {
    writeJson('persistent_window_$id', {
      'windowId': {'uuid': id, 'runtimeType': 'persistent'},
      'properties': {'appId': 'firefox'},
      'metaWindowId': null,
      'isWaitingForSurface': false,
      'displayMode': 'maximized',
      'customExec': null,
      'pid': null,
    });
  }

  void writeWorkspace(
    String id,
    List<String> windowIds, {
    String? forcedCategory,
    LaunchOptions? launchOptions,
  }) {
    writeJson('workspace_$id', {
      'workspaceId': id,
      'forcedCategory': ?forcedCategory,
      'launchOptions': ?launchOptions?.toJson(),
      'tileableWindowList': [
        for (final windowId in windowIds)
          {'uuid': windowId, 'runtimeType': 'persistent'},
      ],
      'selectedIndex': 0,
      'visibleLength': 1,
    });
  }

  void writeScreen(List<String> workspaceIds, {int selectedIndex = 0}) {
    writeJson('screen_$screenId', {
      'screenId': screenId,
      'workspaceList': workspaceIds,
      'selectedIndex': selectedIndex,
    });
  }

  Future<ProviderContainer> start() async {
    final container = ProviderContainer(
      overrides: [persistenceDirectoryProvider.overrideWithValue(directory)],
    );
    addTearDown(container.dispose);
    await container.read(persistentStorageStateProvider.future);
    final subscription = container.listen(
      screenStateProvider(screenId),
      (_, _) {},
    );
    addTearDown(subscription.close);
    return container;
  }

  test(
    'a restored last workspace with windows gets a fresh blank after it',
    () async {
      writeWindow('window-1');
      writeWorkspace(populatedWorkspaceId, ['window-1']);
      writeScreen([populatedWorkspaceId]);

      final container = await start();
      final screen = container.read(screenStateProvider(screenId));

      expect(screen.workspaceList, hasLength(2));
      expect(screen.workspaceList.first, populatedWorkspaceId);
      expect(screen.selectedIndex, 0);

      final freshWorkspaceId = screen.workspaceList.last;
      expect(freshWorkspaceId, isNot(populatedWorkspaceId));
      expect(
        container
            .read(workspaceStateProvider(freshWorkspaceId))
            .applicationTiles,
        isEmpty,
      );
    },
  );

  test('an already empty trailing workspace is kept as is', () async {
    writeWorkspace(populatedWorkspaceId, const []);
    writeScreen([populatedWorkspaceId]);

    final container = await start();
    final screen = container.read(screenStateProvider(screenId));

    expect(screen.workspaceList, [populatedWorkspaceId]);
    expect(screen.selectedIndex, 0);
  });

  test('a workspace emptied of its windows drops its fixed icon', () async {
    writeWindow('window-1');
    writeWorkspace(populatedWorkspaceId, ['window-1'], forcedCategory: 'Video');
    writeScreen([populatedWorkspaceId]);

    final container = await start();
    final workspace = workspaceStateProvider(populatedWorkspaceId);
    expect(container.read(workspace).forcedCategory, WorkspaceCategory.Video);

    await container
        .read(workspace.notifier)
        .removeWindow(container.read(workspace).applicationTiles.single);

    expect(container.read(workspace).applicationTiles, isEmpty);
    expect(container.read(workspace).forcedCategory, isNull);
    // The emptied workspace is the last again: the blank after it goes.
    await pumpEventQueue();
    expect(container.read(screenStateProvider(screenId)).workspaceList, [
      populatedWorkspaceId,
    ]);
  });

  group('a screen always ends with an empty workspace, its "+"', () {
    Future<ProviderContainer> startPopulated() async {
      writeWindow('window-1');
      writeWorkspace(populatedWorkspaceId, ['window-1']);
      writeScreen([populatedWorkspaceId]);
      final container = await start();
      expect(
        container.read(screenStateProvider(screenId)).workspaceList,
        hasLength(2),
      );
      return container;
    }

    void expectNewWorkspaceSlot(ProviderContainer container) {
      final list = container.read(screenStateProvider(screenId)).workspaceList;
      expect(list.first, populatedWorkspaceId);
      expect(list.last, isNot(populatedWorkspaceId));
      expect(
        container.read(workspaceStateProvider(list.last)).applicationTiles,
        isEmpty,
      );
    }

    test('when the list loses its last workspace', () async {
      final container = await startPopulated();
      final notifier = container.read(screenStateProvider(screenId).notifier);

      notifier.removeWorkspace(
        container.read(screenStateProvider(screenId)).workspaceList.last,
      );

      expectNewWorkspaceSlot(container);
    });

    test(
      'when a workspace emptied for an instant gets its window back',
      () async {
        final container = await startPopulated();
        final workspace = container.read(
          workspaceStateProvider(populatedWorkspaceId).notifier,
        );
        final window = container
            .read(workspaceStateProvider(populatedWorkspaceId))
            .applicationTiles
            .single;

        // Emptied, the workspace before the blank one schedules the removal
        // of that blank; the window is back before it runs.
        await workspace.removeWindow(window);
        await workspace.addWindow(window);
        await pumpEventQueue();

        expectNewWorkspaceSlot(container);
      },
    );
  });

  test('a fixed icon saved on an empty workspace does not come back with '
      'its first window', () async {
    writeWindow('window-1');
    writeWorkspace('workspace-other', ['window-1']);
    writeWorkspace(populatedWorkspaceId, const [], forcedCategory: 'Video');
    writeScreen(['workspace-other', populatedWorkspaceId]);

    final container = await start();
    final window = container
        .read(workspaceStateProvider('workspace-other'))
        .applicationTiles
        .single;
    final workspace = workspaceStateProvider(populatedWorkspaceId);
    await container.read(workspace.notifier).addWindow(window);

    expect(container.read(workspace).applicationTiles, hasLength(1));
    expect(container.read(workspace).forcedCategory, isNull);
  });

  test('the blank last workspace selected in time is not removed', () async {
    writeWindow('window-1');
    writeWorkspace(populatedWorkspaceId, ['window-1']);
    writeScreen([populatedWorkspaceId]);

    final container = await start();
    final screen = container.read(screenStateProvider(screenId).notifier);
    final workspace = container.read(
      workspaceStateProvider(populatedWorkspaceId).notifier,
    );
    final window = container
        .read(workspaceStateProvider(populatedWorkspaceId))
        .applicationTiles
        .single;
    final blank = container
        .read(screenStateProvider(screenId))
        .workspaceList
        .last;

    // Emptied, the workspace schedules the removal of the blank after it;
    // the blank is selected before that runs.
    await workspace.removeWindow(window);
    screen.selectWorkspace(1);
    await pumpEventQueue();

    final state = container.read(screenStateProvider(screenId));
    expect(state.workspaceList, contains(blank));
    expect(state.selectedIndex, lessThan(state.workspaceList.length));
  });

  group('window changes made at the same time all apply', () {
    const otherWorkspaceId = 'workspace-other';

    Future<(ProviderContainer, IList<ApplicationTileId>)> startTwo() async {
      writeWindow('window-1');
      writeWindow('window-2');
      writeWorkspace(otherWorkspaceId, ['window-1', 'window-2']);
      writeWorkspace(populatedWorkspaceId, const []);
      writeScreen([otherWorkspaceId, populatedWorkspaceId]);
      final container = await start();
      final windows = container
          .read(workspaceStateProvider(otherWorkspaceId))
          .applicationTiles;
      // The shell maps the windows of its screens' workspaces when it starts;
      // this screen is not registered with it.
      for (final window in windows) {
        container
            .read(windowWorkspaceMapProvider.notifier)
            .set(window, otherWorkspaceId);
      }
      return (container, windows);
    }

    test('two windows moved onto a workspace together', () async {
      final (container, windows) = await startTwo();
      final workspace = workspaceStateProvider(populatedWorkspaceId);

      // The second move starts while the first one still reads the desktop
      // entries to name the workspace's category.
      await Future.wait([
        for (final window in windows)
          container.read(workspace.notifier).addWindow(window),
      ]);

      expect(container.read(workspace).applicationTiles, windows);
      expect(
        container
            .read(workspaceStateProvider(otherWorkspaceId))
            .applicationTiles,
        isEmpty,
      );
      for (final window in windows) {
        expect(
          container.read(windowWorkspaceMapProvider)[window],
          populatedWorkspaceId,
        );
      }
    });

    test('a window removed while another one arrives', () async {
      final (container, windows) = await startTwo();
      final other = workspaceStateProvider(otherWorkspaceId);

      await Future.wait([
        container.read(other.notifier).removeWindow(windows.first),
        container
            .read(workspaceStateProvider(populatedWorkspaceId).notifier)
            .addWindow(windows.last),
      ]);

      expect(container.read(other).applicationTiles, isEmpty);
      expect(
        container
            .read(workspaceStateProvider(populatedWorkspaceId))
            .applicationTiles,
        [windows.last],
      );
    });
  });

  group('the selected tile sent above the first workspace', () {
    Future<ProviderContainer> startWith(List<String> windows) async {
      windows.forEach(writeWindow);
      writeWorkspace(
        populatedWorkspaceId,
        windows,
        launchOptions: const LaunchOptions(private: true),
      );
      writeScreen([populatedWorkspaceId]);
      final container = await start();
      for (final window in windows) {
        container
            .read(windowWorkspaceMapProvider.notifier)
            .set(ApplicationTileId(window), populatedWorkspaceId);
      }
      container
          .read(screenStateProvider(screenId).notifier)
          .moveSelectedTileableToWorkspace(-1);
      await pumpEventQueue();
      return container;
    }

    test('gets a new workspace, which is selected', () async {
      final container = await startWith(['window-1', 'window-2']);

      final screen = container.read(screenStateProvider(screenId));
      expect(screen.workspaceList, hasLength(3));
      expect(screen.workspaceList[1], populatedWorkspaceId);
      expect(screen.selectedIndex, 0);
      final added = container.read(
        workspaceStateProvider(screen.workspaceList.first),
      );
      expect(added.applicationTiles, [const ApplicationTileId('window-1')]);
      expect(added.launchOptions.private, isTrue);
      expect(
        container
            .read(workspaceStateProvider(populatedWorkspaceId))
            .applicationTiles,
        [const ApplicationTileId('window-2')],
      );
    });

    test('stays when it is alone in its workspace', () async {
      final container = await startWith(['window-1']);

      final screen = container.read(screenStateProvider(screenId));
      expect(screen.workspaceList, hasLength(2));
      expect(screen.workspaceList.first, populatedWorkspaceId);
      expect(screen.selectedIndex, 0);
    });
  });

  test(
    'a workspace moved to another screen goes before its blank one',
    () async {
      const target = 'screen-b';
      writeWindow('window-1');
      writeWindow('window-2');
      writeWorkspace(populatedWorkspaceId, ['window-1']);
      writeWorkspace('workspace-b', ['window-2']);
      writeWorkspace('blank-b', const []);
      writeScreen([populatedWorkspaceId]);
      writeJson('screen_$target', {
        'screenId': target,
        'workspaceList': ['workspace-b', 'blank-b'],
        'selectedIndex': 0,
      });
      final container = await start();

      // Nothing shows the target: it is first read by the move.
      container
          .read(screenStateProvider(screenId).notifier)
          .moveWorkspaceToScreen(populatedWorkspaceId, target);
      await pumpEventQueue();

      final source = container.read(screenStateProvider(screenId));
      expect(source.workspaceList, hasLength(1));
      expect(source.workspaceList, isNot(contains(populatedWorkspaceId)));
      final moved = container.read(screenStateProvider(target));
      expect(moved.workspaceList, [
        'workspace-b',
        populatedWorkspaceId,
        'blank-b',
      ]);
      expect(moved.selectedIndex, 0);
      await flushPendingWrites();
      final saved =
          jsonDecode(
                File(
                  '${directory.path}/screen_$target.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      expect(jsonEncode(saved), contains(populatedWorkspaceId));
    },
  );

  group("a new workspace's launch options", () {
    const chosen = LaunchOptions(
      displayMode: DisplayMode.floating,
      persistent: false,
    );
    LaunchOptions optionsOf(ProviderContainer container, int index) => container
        .read(
          workspaceStateProvider(
            container.read(screenStateProvider(screenId)).workspaceList[index],
          ),
        )
        .launchOptions;
    void choose(ProviderContainer container, int index, LaunchOptions options) {
      container
          .read(
            workspaceStateProvider(
              container
                  .read(screenStateProvider(screenId))
                  .workspaceList[index],
            ).notifier,
          )
          .setLaunchOptions(options);
    }

    test('are those of the one before', () async {
      writeWindow('window-1');
      writeWorkspace(populatedWorkspaceId, const []);
      writeScreen([populatedWorkspaceId]);
      final container = await start();
      choose(container, 0, chosen);

      await container
          .read(workspaceStateProvider(populatedWorkspaceId).notifier)
          .addWindow(const ApplicationTileId('window-1'));
      await container.pump();

      expect(
        container.read(screenStateProvider(screenId)).workspaceList,
        hasLength(2),
      );
      expect(optionsOf(container, 1), chosen);
    });

    test(
      'are those of the one before, added as the screen is restored',
      () async {
        writeWindow('window-1');
        writeWorkspace(populatedWorkspaceId, [
          'window-1',
        ], launchOptions: chosen);
        writeScreen([populatedWorkspaceId]);
        final container = await start();
        await container.pump();

        expect(optionsOf(container, 1), chosen);
      },
    );

    test('follow them until its own are changed', () async {
      writeWindow('window-1');
      writeWorkspace(populatedWorkspaceId, ['window-1']);
      writeScreen([populatedWorkspaceId]);
      final container = await start();
      await container.pump();

      choose(container, 0, chosen);
      await container.pump();
      expect(optionsOf(container, 1), chosen);

      const own = LaunchOptions(private: true);
      choose(container, 1, own);
      await container.pump();
      expect(optionsOf(container, 0), chosen);

      choose(container, 0, const LaunchOptions());
      await container.pump();
      expect(optionsOf(container, 1), own);
    });
  });

  test('an empty workspace refuses a fixed icon', () async {
    writeWorkspace(populatedWorkspaceId, const []);
    writeScreen([populatedWorkspaceId]);

    final container = await start();
    final workspace = workspaceStateProvider(populatedWorkspaceId);
    await container
        .read(workspace.notifier)
        .setForcedCategory(WorkspaceCategory.Video);

    expect(container.read(workspace).forcedCategory, isNull);
  });

  test('a fresh screen starts with a single empty workspace', () async {
    final container = await start();
    final screen = container.read(screenStateProvider(screenId));

    expect(screen.workspaceList, hasLength(1));
    expect(screen.selectedIndex, 0);
    expect(
      container
          .read(workspaceStateProvider(screen.workspaceList.single))
          .applicationTiles,
      isEmpty,
    );
  });

  test('the selected workspace index is clamped to the list', () async {
    writeWorkspace(populatedWorkspaceId, const []);
    writeJson('screen_$screenId', {
      'screenId': screenId,
      'workspaceList': [populatedWorkspaceId],
      'selectedIndex': 4,
    });

    final container = await start();

    expect(container.read(screenStateProvider(screenId)).selectedIndex, 0);
  });

  test('the status bar is shown until hidden, which is saved', () async {
    writeWorkspace(populatedWorkspaceId, const []);
    // Saved before the setting existed.
    writeScreen([populatedWorkspaceId]);

    final container = await start();
    final screen = screenStateProvider(screenId);
    expect(container.read(screen).showStatusBar, isTrue);
    container.read(screen.notifier).toggleStatusBar();
    expect(container.read(screen).showStatusBar, isFalse);
    await pumpEventQueue();
    await flushPendingWrites();

    final restarted = await start();
    expect(restarted.read(screen).showStatusBar, isFalse);
  });
}
