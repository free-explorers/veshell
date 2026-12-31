import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'hosted_tiles.g.dart';

/// A native application's tile shown in another tile's dialog area.
@immutable
class HostedTile {
  const HostedTile({required this.tile, required this.host});

  final ApplicationTileId tile;
  final ApplicationTileId host;

  @override
  bool operator ==(Object other) =>
      other is HostedTile && other.tile == tile && other.host == host;

  @override
  int get hashCode => Object.hash(tile, host);
}

/// The native applications' tiles open over another tile rather than in a
/// workspace: a link followed from a chat, a folder shown from a download, a
/// page a page opened, oldest first.
///
/// Such a tile is a tile like any other (its state, its window, its
/// application); only its place differs. Taking it out gives it one in its
/// host's workspace, and nothing it holds starts again. It does not outlive
/// its closing (`ApplicationTileState` removes it then), nor the session.
///
/// The tiles read it, so it must listen to none of them.
@Riverpod(keepAlive: true)
class HostedTiles extends _$HostedTiles {
  @override
  IList<HostedTile> build() => const IListConst([]);

  /// The tile [tile] is shown over; null when it has a place of its own.
  ApplicationTileId? hostOf(ApplicationTileId tile) =>
      state.where((hosted) => hosted.tile == tile).firstOrNull?.host;

  /// Whether [host] shows tiles of others.
  bool isHost(ApplicationTileId host) =>
      state.any((hosted) => hosted.host == host);

  /// Opens a native application on [nativeState] over [host]. Its area shows
  /// the newest unless another one was chosen: see `bringWindowIntoView`, and
  /// `keepDialogAreaSelection` for one opened in the background. It is private
  /// when [host] is.
  ApplicationTileId open(
    NativeState nativeState, {
    required ApplicationTileId host,
    ApplicationTileId? id,
  }) {
    final manager = ref.read(windowManagerProvider.notifier);
    final tile = manager.createNativeWindow(
      nativeState,
      id: id,
      private: ref.readApplicationTile(host).private,
    );
    manager.markHosted(tile, hosted: true);
    state = state.add(HostedTile(tile: tile, host: host));
    return tile;
  }

  /// Gives [tile] a place of its own, right after its host, and selects it.
  Future<void> extract(ApplicationTileId tile) async {
    if (hostOf(tile) case final host?) {
      await _place(tile, host, select: true);
    }
  }

  /// [host] no longer has an area to show its tiles in (it goes, or shows its
  /// window on its own): they take a place next to it, and go on.
  Future<void> releaseAll(ApplicationTileId host) async {
    // One after the other: each changes the same workspace.
    for (final (index, tile) in _tilesOf(host).indexed) {
      await _place(tile, host, distance: index + 1);
    }
  }

  /// [host] is closed for good, with everything it shows.
  void closeAll(ApplicationTileId host) {
    for (final tile in _tilesOf(host)) {
      ref.applicationTileNotifier(tile).closeWindow(forceRemove: true);
    }
  }

  /// What [host] shows is [private] as it is.
  void setPrivate(ApplicationTileId host, {required bool private}) {
    for (final tile in _tilesOf(host)) {
      ref.applicationTileNotifier(tile).setPrivate(private: private);
    }
  }

  /// [tile] is no longer hosted: it was placed, or removed.
  void forget(ApplicationTileId tile) {
    if (hostOf(tile) == null) {
      return;
    }
    state = state.removeWhere((hosted) => hosted.tile == tile);
    ref.read(windowManagerProvider.notifier).markHosted(tile, hosted: false);
  }

  List<ApplicationTileId> _tilesOf(ApplicationTileId host) => [
    for (final hosted in state)
      if (hosted.host == host) hosted.tile,
  ];

  Future<void> _place(
    ApplicationTileId tile,
    ApplicationTileId host, {
    int distance = 1,
    bool select = false,
  }) async {
    final workspaceId = ref.read(windowWorkspaceMapProvider).get(host);
    if (workspaceId == null) {
      return;
    }
    forget(tile);
    final index = ref.readWorkspace(workspaceId).applicationTiles.indexOf(host);
    await ref
        .workspaceNotifier(workspaceId)
        .insertWindow(tile, index + distance, selectWindow: select);
  }
}

/// The tile [tile] is shown over; null when it has a place of its own.
@riverpod
ApplicationTileId? hostOfTile(Ref ref, ApplicationTileId tile) {
  ref.watch(hostedTilesProvider);
  return ref.read(hostedTilesProvider.notifier).hostOf(tile);
}

/// The tiles shown over [host], oldest first.
@riverpod
IList<ApplicationTileId> hostedTilesOf(Ref ref, WindowId host) => ref
    .watch(hostedTilesProvider)
    .where((hosted) => hosted.host == host)
    .map((hosted) => hosted.tile)
    .toIList();
