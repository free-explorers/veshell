import 'dart:async';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/default_applications/model/open_request.dart';
import 'package:shell/default_applications/provider/default_applications.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/provider/file_opener.dart';
import 'package:shell/meta_window/provider/meta_window_window_map.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/notification/provider/notification_routing.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/window_manager/matching_engine.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/window/provider/window_navigation.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'open_requests.g.dart';

final _log = Logger('OpenRequests');

/// Opens in the shell's applications what the other ones ask for (see
/// `docs/specifications/default_applications.md`): over the window the user
/// acted in, which keeps its place, as a tab that can be taken out to a tile
/// of its own.
@Riverpod(keepAlive: true)
class OpenRequests extends _$OpenRequests {
  static const _channel = MethodChannel('veshell/open', JSONMethodCodec());

  @override
  void build() {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'open') {
        return;
      }
      try {
        await open(
          OpenRequest.fromJson((call.arguments as Map).cast<String, dynamic>()),
        );
      } on Object catch (error, stackTrace) {
        // The compositor would be told, and nobody else.
        _log.severe('Nothing opened', error, stackTrace);
      }
    });
    ref.onDispose(() => _channel.setMethodCallHandler(null));
  }

  Future<void> open(OpenRequest request) async {
    final app = nativeApplicationForAppId(
      request.appId ??
          ref.read(
            defaultApplicationIdProvider(DefaultApplication.fileManager),
          ),
    );
    if (app == null) {
      // Another file manager: started as any application starts it.
      for (final uri in request.targets) {
        if (uri.isScheme('file')) {
          final folder = request.select ? uri.resolve('.') : uri;
          await ref
              .read(fileOpenerProvider.notifier)
              .openFile(DirectoryPath(folder.toFilePath()));
        }
      }
      return;
    }
    final origin = _originOf(request);
    for (final uri in request.targets) {
      final state = await app.stateForUri(uri, select: request.select);
      if (state == null) {
        _log.warning('${app.appId} does not open ${uri.scheme}: addresses');
        continue;
      }
      if (origin != null && _canHost(origin, app)) {
        final tile = ref
            .read(hostedTilesProvider.notifier)
            .open(state, host: origin);
        bringWindowIntoView(ref, tile);
        continue;
      }
      final workspaceId =
          (origin == null
              ? null
              : ref.read(windowWorkspaceMapProvider).get(origin)) ??
          ref.read(focusedWorkspaceIdProvider);
      if (workspaceId == null) {
        return;
      }
      final tile = ref
          .read(windowManagerProvider.notifier)
          .createNativeWindow(
            state,
            private: origin != null && ref.readApplicationTile(origin).private,
          );
      await ref.workspaceNotifier(workspaceId).insertWindowAfterSelected(tile);
      bringWindowIntoView(ref, tile);
    }
  }

  /// The tile the user acted in: the one of the window the application named,
  /// else the one that has the keyboard.
  ApplicationTileId? _originOf(OpenRequest request) {
    final named = request.originMetaWindowId;
    if (named != null) {
      final window = ref.read(metaWindowWindowMapProvider).get(named);
      if (window != null) {
        final root = ref
            .read(matchingEngineProvider.notifier)
            .rootTileFor(window);
        // The launcher's window leaves with the overview: what it opens goes
        // to a tile.
        return root is ApplicationTileId
            ? ref.read(hostedTilesProvider.notifier).hostOf(root) ?? root
            : null;
      }
    }
    final workspaceId = ref.read(focusedWorkspaceIdProvider);
    if (workspaceId == null) {
      return null;
    }
    final workspace = ref.readWorkspace(workspaceId);
    return workspace.selectedIndex < workspace.applicationTiles.length
        ? workspace.applicationTiles[workspace.selectedIndex]
        : null;
  }

  /// Whether [tile] shows [app] over its window: an open tile that has a
  /// dialog area, of another application.
  bool _canHost(ApplicationTileId tile, NativeApplication app) {
    final window = ref.readApplicationTile(tile);
    return window.isOpen &&
        window.properties.appId != app.appId &&
        switch (window.displayMode) {
          DisplayMode.maximized || DisplayMode.fullscreen => true,
          DisplayMode.floating || DisplayMode.game => false,
        };
  }
}
