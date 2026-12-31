import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/dialog_area_entry.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_manager_state.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/selected_dialog_for_window.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

const _workspace = 'ws';
const _host = ApplicationTileId('host');
const _other = ApplicationTileId('other');

class _Manager extends WindowManager {
  int _created = 0;

  /// The tiles made private.
  final private = <ApplicationTileId>{};

  @override
  WindowManagerState build() => WindowManagerState(windows: <WindowId>{}.lock);

  @override
  ApplicationTileId createNativeWindow(
    NativeState nativeState, {
    ApplicationTileId? id,
    NativeState? launchedOn,
    bool persistent = true,
    bool private = false,
  }) {
    final tile = ApplicationTileId('page${++_created}');
    if (private) {
      this.private.add(tile);
    }
    return tile;
  }
}

/// [_other] is private.
class _Tile extends ApplicationTileState {
  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: 'app'),
    private: windowId == _other,
  );
}

class _Workspace extends WorkspaceState {
  @override
  Workspace build(WorkspaceId workspaceId) => Workspace(
    workspaceId: workspaceId,
    applicationTiles: [_host, _other].lock,
    selectedIndex: 0,
    visibleLength: 1,
  );

  @override
  Future<void> insertWindow(
    ApplicationTileId windowId,
    int index, {
    bool selectWindow = false,
  }) async {
    state = state.copyWith(
      applicationTiles: state.applicationTiles.insert(index, windowId),
      selectedIndex: selectWindow ? index : state.selectedIndex,
    );
  }
}

class _Map extends WindowWorkspaceMap {
  @override
  IMap<WindowId, WorkspaceId> build() =>
      <WindowId, WorkspaceId>{_host: _workspace, _other: _workspace}.lock;
}

void main() {
  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        windowManagerProvider.overrideWith(_Manager.new),
        workspaceStateProvider(_workspace).overrideWith(_Workspace.new),
        windowWorkspaceMapProvider.overrideWith(_Map.new),
        applicationTileStateProvider.overrideWith2((_) => _Tile()),
      ],
    )..listen(workspaceStateProvider(_workspace), (_, _) {});
    addTearDown(container.dispose);
  });

  HostedTiles hosted() => container.read(hostedTilesProvider.notifier);
  ApplicationTileId open() => hosted().open(
    const BrowserNativeState(url: 'https://a.org'),
    host: _host,
  );
  Workspace workspace() => container.read(workspaceStateProvider(_workspace));
  Set<String> marked() => container.read(windowManagerProvider).hosted.unlock;

  test('opens over its host, outside the workspace', () {
    final tile = open();

    expect(hosted().hostOf(tile), _host);
    expect(hosted().isHost(_host), isTrue);
    expect(container.read(hostedTilesOfProvider(_host)), [tile]);
    expect(workspace().applicationTiles, [_host, _other]);
    expect(marked(), {tile.uuid});
  });

  test('is private when its host is', () {
    open();
    final manager = container.read(windowManagerProvider.notifier) as _Manager;
    expect(manager.private, isEmpty);

    final tile = hosted().open(
      const BrowserNativeState(url: 'https://a.org'),
      host: _other,
    );
    expect(manager.private, {tile});
  });

  test('extracted, takes the place after its host, selected', () async {
    final tile = open();
    await hosted().extract(tile);

    expect(workspace().applicationTiles, [_host, tile, _other]);
    expect(workspace().selectedIndex, 1);
    expect(hosted().hostOf(tile), isNull);
    expect(marked(), isEmpty);
  });

  test('released, all take a place in their order, unselected', () async {
    final first = open();
    final second = open();
    await hosted().releaseAll(_host);

    expect(workspace().applicationTiles, [_host, first, second, _other]);
    expect(workspace().selectedIndex, 0);
    expect(hosted().isHost(_host), isFalse);
  });

  group('the area shows', () {
    late ApplicationTileId first;
    late ApplicationTileId second;
    ApplicationTileId? shown() =>
        container.read(shownHostedTileProvider(_host));

    setUp(() {
      container.listen(selectedDialogForWindowProvider(_host), (_, _) {});
      first = open();
      second = open();
    });

    test('the newest, else the chosen one', () {
      expect(shown(), second);

      container
          .read(selectedDialogForWindowProvider(_host).notifier)
          .select(HostedTileEntry(first));
      expect(shown(), first);

      // It went: the newest again.
      hosted().forget(first);
      expect(shown(), second);
    });

    test('nothing of another tile', () {
      expect(container.read(shownHostedTileProvider(_other)), isNull);
    });
  });
}
