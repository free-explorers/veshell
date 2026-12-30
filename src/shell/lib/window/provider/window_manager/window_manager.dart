import 'dart:async';
import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:logging/logging.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/pointer_screen.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/dialog_area_entry.dart';
import 'package:shell/window/model/dialog_window.dart';
import 'package:shell/window/model/ephemeral_window.dart';
import 'package:shell/window/model/matching_decision.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_manager_state.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_set_for_window.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/ephemeral_window_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/restored_tiles.dart';
import 'package:shell/window/provider/window_manager/matching_decision_recorder.dart';
import 'package:shell/window/provider/window_manager/title_reassociation.dart';
import 'package:shell/window/util/private_process.dart';
import 'package:shell/workspace/model/launch_options.serializable.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:uuid/uuid.dart';

part 'window_manager.g.dart';

final _log = Logger('WindowManager');

/// Window manager
@Riverpod(keepAlive: true)
@JsonPersist()
class WindowManager extends _$WindowManager {
  final _uuidGenerator = const Uuid();

  @override
  WindowManagerState build() {
    final storage = ref.watch(persistentStorageStateProvider).requireValue;
    persist(
      storage,
      options: const StorageOptions(cacheTime: StorageCacheTime.unsafe_forever),
    );

    // What the last session had open over another tile went with it, and so
    // did the tiles that are not persistent. One whose state file is missing
    // cannot be restored: reading its provider would throw forever.
    final hosted = stateOrNull?.hosted ?? const ISetConst<String>({});
    final gone = {
      for (final uuid in hosted) ApplicationTileId(uuid),
      ...?stateOrNull?.windows.whereType<ApplicationTileId>().where(
        (id) => !isTileRestored(storage, id),
      ),
    };
    for (final id in gone) {
      unawaited(Future.value(storage.delete(applicationTileStorageKey(id))));
    }

    return stateOrNull?.copyWith(
          hosted: const ISetConst({}),
          windows: state.windows
              .whereType<ApplicationTileId>()
              .where((id) => !gone.contains(id))
              // Widen back to `WindowId`: `whereType` would otherwise leave an
              // `ISet<ApplicationTileId>` behind and adding a dialog/ephemeral
              // id to it throws at runtime.
              .map<WindowId>((id) => id)
              .toISet(),
        ) ??
        WindowManagerState(windows: <WindowId>{}.lock);
  }

  /// Create application tile for desktop entry, with a copy of [options].
  ApplicationTileId createApplicationTileForDesktopEntry(
    LocalizedDesktopEntry entry, {
    LaunchOptions options = const LaunchOptions(),
  }) {
    final windowId = ApplicationTileId(_uuidGenerator.v4());
    _log.info('Creating new ApplicationTile $windowId');
    final appId = entry.desktopEntry.id ?? '';
    // A native application opens at once on its initial state: there is no
    // process to start, so no reason to stop on the placeholder.
    final nativeState = nativeApplicationForAppId(
      appId,
    )?.initialState(home: Platform.environment['HOME'] ?? '/');
    final applicationTile = ApplicationTile(
      windowId: windowId,
      properties: WindowProperties(
        appId: appId,
        // A native application names its tile from its state.
        title: nativeState == null
            ? entry.entries[DesktopEntryKey.name.string]
            : nativeTitle(nativeState, ref.read(shellLocalizationsProvider)),
      ),
      source: nativeState == null
          ? TileSource.client(displayMode: options.displayMode)
          : TileSource.native(
              state: nativeStateWithPrivacy(
                nativeState,
                private: options.private,
              ),
              isOpen: true,
            ),
      persistent: options.persistent,
      private: options.private,
    );

    ref.applicationTileNotifier(windowId).initialize(applicationTile);

    state = state.copyWith(windows: state.windows.add(windowId));
    return windowId;
  }

  /// Creates the tile of a native application, open on [nativeState]: a
  /// Terminal opened from Files in a folder, a page a page opened. It is [id]
  /// when the application named it already.
  ///
  /// [launchedOn] is [nativeState] when it is a bookmark of the user's, which
  /// a [private] tile may keep.
  ApplicationTileId createNativeWindow(
    NativeState nativeState, {
    ApplicationTileId? id,
    NativeState? launchedOn,
    bool persistent = true,
    bool private = false,
  }) {
    final windowId = id ?? ApplicationTileId(_uuidGenerator.v4());
    _log.info('Creating new native ApplicationTile $windowId');
    final shown = nativeStateWithPrivacy(nativeState, private: private);
    final applicationTile = ApplicationTile(
      windowId: windowId,
      properties: WindowProperties(
        appId: nativeApplicationOf(nativeState).appId,
        title: nativeTitle(shown, ref.read(shellLocalizationsProvider)),
      ),
      source: TileSource.native(
        state: shown,
        launchedOn: launchedOn,
        isOpen: true,
      ),
      persistent: persistent,
      private: private,
    );
    ref.applicationTileNotifier(windowId).initialize(applicationTile);
    state = state.copyWith(windows: state.windows.add(windowId));
    return windowId;
  }

  /// Create application tile for desktop entry
  EphemeralWindowId createEphemeralWindowForDesktopEntry(
    LocalizedDesktopEntry entry,
    ScreenId screenId,
  ) {
    final windowId = EphemeralWindowId(_uuidGenerator.v4());
    _log.info('Creating new EphemeralWindow $windowId');
    final ephemeralWindow = EphemeralWindow(
      windowId: windowId,
      screenId: screenId,
      properties: WindowProperties(
        appId: entry.desktopEntry.id ?? '',
        title: entry.entries[DesktopEntryKey.name.string],
      ),
    );

    ref.ephemeralWindowNotifier(windowId).initialize(ephemeralWindow);

    state = state.copyWith(windows: state.windows.add(windowId));
    return windowId;
  }

  /// Creates an ephemeral window for [metaWindowId] on [screenId], with the
  /// native window's properties, without attaching it yet: the caller adds it
  /// to the overview first, so the window can be revealed as soon as it is
  /// attached (see `OverviewState.adoptMetaWindow`).
  Future<EphemeralWindowId> createEphemeralWindowForMetaWindow(
    MetaWindowId metaWindowId,
    ScreenId screenId,
  ) async {
    final windowId = EphemeralWindowId(_uuidGenerator.v4());
    _log.info(
      'Creating new EphemeralWindow $windowId for surface $metaWindowId',
    );
    final metaWindow = ref.readMetaWindow(metaWindowId);
    final desktopEntryForSurface = await ref.read(
      localizedDesktopEntryForIdProvider(metaWindow.appId ?? '').future,
    );
    ref
        .ephemeralWindowNotifier(windowId)
        .initialize(
          EphemeralWindow(
            windowId: windowId,
            screenId: screenId,
            properties: WindowProperties.fromMetaWindow(metaWindow).copyWith(
              appId:
                  desktopEntryForSurface?.desktopEntry.id ??
                  (metaWindow.appId ?? ''),
            ),
          ),
        );
    state = state.copyWith(windows: state.windows.add(windowId));
    return windowId;
  }

  Future<ApplicationTileId> createApplicationTileForMetaWindow({
    required MetaWindowId metaWindowId,
    DisplayMode? displayMode,
  }) async {
    // create a new window
    final windowId = ApplicationTileId(_uuidGenerator.v4());

    _log.info(
      'Creating new ApplicationTile $windowId for surface $metaWindowId',
    );

    final metaWindow = ref.readMetaWindow(metaWindowId);

    final desktopEntryForSurface = await ref.read(
      localizedDesktopEntryForIdProvider(metaWindow.appId ?? '').future,
    );

    final applicationTile = ApplicationTile(
      windowId: windowId,
      properties: WindowProperties.fromMetaWindow(metaWindow).copyWith(
        appId:
            desktopEntryForSurface?.desktopEntry.id ?? (metaWindow.appId ?? ''),
      ),
      metaWindowId: metaWindowId,
      source: TileSource.client(
        displayMode: displayMode ?? DisplayMode.maximized,
      ),
      // A further window of a private tile's application.
      private: ref.runsPrivateTile(state.windows, metaWindow.pid),
    );

    // The matcher chose this tile for the native window; if a late relation
    // re-routes the window into a dialog, this now-empty tile is disposable
    // (see `detachForReroute`).
    ref.applicationTileNotifier(windowId)
      ..initialize(applicationTile)
      ..markAutoCreatedForMatching();

    state = state.copyWith(windows: state.windows.add(windowId));

    // A window nobody placed opens where the user is looking.
    final focusedScreenId = ref.read(placementScreenProvider);
    final screenIds = ref.read(screenManagerProvider).screenIds;
    final targetScreenId =
        focusedScreenId ?? (screenIds.isEmpty ? null : screenIds.first);

    if (targetScreenId == null) {
      _log.warning(
        'No screen available; window $windowId was created but not placed',
      );
      return windowId;
    }

    final screenState = ref.readScreen(targetScreenId);

    await ref
        .workspaceNotifier(screenState.workspaceList[screenState.selectedIndex])
        .addWindow(windowId);

    return windowId;
  }

  DialogWindowId createDialogWindowForMetaWindow(
    MetaWindowId metaWindowId,
    WindowId ownerWindowId,
  ) {
    // A tile shown over another one has no dialog area: its dialogs open in
    // the one it is in.
    final parentWindowId = ownerWindowId is ApplicationTileId
        ? ref.read(hostedTilesProvider.notifier).hostOf(ownerWindowId) ??
              ownerWindowId
        : ownerWindowId;
    // create a new window
    final windowId = DialogWindowId(_uuidGenerator.v4());
    final metaWindow = ref.readMetaWindow(metaWindowId);
    // A dialog is no longer a tile's own window: a late title must not try to
    // move it between tiles.
    ref.read(titleReassociationProvider.notifier).cancel(metaWindowId);

    _log.info('Creating new DialogWindow $windowId for MetaWindow $metaWindow');

    final dialogWindow = DialogWindow(
      windowId: windowId,
      metaWindowId: metaWindow.id,
      properties: WindowProperties.fromMetaWindow(metaWindow),
      parentWindowId: parentWindowId,
    );

    ref.dialogWindowNotifier(windowId).initialize(dialogWindow);

    state = state.copyWith(windows: state.windows.add(windowId));

    ref.dialogSetNotifier(parentWindowId).add(windowId);
    return windowId;
  }

  /// Promotes the tile's sole dialog to its displayed window.
  ///
  /// Called when a tile loses the native window it displayed. If the tile is
  /// left owning exactly one dialog and that dialog is a regular toplevel (see
  /// [isExtractableDialog]), the dialog is the application's real window that
  /// was mistakenly attached as a dialog — Sweet Home 3D maps a transient
  /// "win0", the launch settles, then the real window opens just before the
  /// transient closes. Promoting it keeps the window visible in its own tile
  /// instead of burying it in the dialog area of a tile that shows nothing.
  ///
  /// A genuine dialog (modal, client-parented or fixed-size) is never promoted:
  /// it stays in the dialog area, shown over the tile's placeholder.
  void promoteSoleExtractableDialogForTile(WindowId tile) {
    if (tile is DialogWindowId) {
      return;
    }
    final dialogIds = ref.readDialogSet(tile);
    if (dialogIds.length != 1) {
      return;
    }
    final dialogId = dialogIds.first;
    final MetaWindowId metaWindowId;
    final MetaWindow metaWindow;
    try {
      metaWindowId = ref.readDialogWindow(dialogId).metaWindowId;
      metaWindow = ref.readMetaWindow(metaWindowId);
    } on Object {
      // The dialog or its window is already gone; nothing to promote.
      return;
    }
    if (!isExtractableDialog(metaWindow)) {
      return;
    }

    _log.info(
      'Promoting sole dialog $dialogId (meta window $metaWindowId) to tile '
      '$tile: its displayed window left and the dialog is a regular toplevel',
    );
    recordMatchingDecision(
      ref,
      () => MatchingDecision.promote(
        windowId: windowIdKey(tile),
        dialogWindowId: dialogId.uuid,
        metaWindowId: metaWindowId,
      ),
    );

    // Detach the native window from the dialog silently (no rebroadcast may
    // route it back), then drop the now-empty dialog and hand the window to the
    // tile. The tile's display selection shows it and adopts its identity.
    ref.dialogWindowNotifier(dialogId)
      ..removeMetaWindow(metaWindowId, shouldNotify: false)
      ..removeWindow();

    switch (tile) {
      case ApplicationTileId():
        ref.applicationTileNotifier(tile).addMetaWindow(metaWindowId);
      case EphemeralWindowId():
        ref.ephemeralWindowNotifier(tile).addMetaWindow(metaWindowId);
      case DialogWindowId():
        break;
    }
  }

  /// Remembers whether [tile] is shown over another one (see `HostedTiles`).
  void markHosted(ApplicationTileId tile, {required bool hosted}) {
    state = state.copyWith(
      hosted: hosted
          ? state.hosted.add(tile.uuid)
          : state.hosted.remove(tile.uuid),
    );
  }

  void removeWindow(WindowId windowId) {
    _log.info('Removing window: $windowId');
    state = state.copyWith(windows: state.windows.remove(windowId));
  }
}
