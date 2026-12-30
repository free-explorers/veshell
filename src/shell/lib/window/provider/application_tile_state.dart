import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/application/model/launch_handle.dart';
import 'package:shell/application/model/resume_launch_plan.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/meta_window/provider/process_info_state.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/platform/model/event/meta_window_patches/meta_window_patches.serializable.dart';
import 'package:shell/platform/model/event/process_info/process_info.serializable.dart';
import 'package:shell/platform/model/request/window_preview/window_preview.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/systemd/provider/session_guard.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_preview_path.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/dialog_set_for_window.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/process_command_owners.dart';
import 'package:shell/window/provider/resume_context_capture.dart';
import 'package:shell/window/provider/starting_tiles.dart';
import 'package:shell/window/provider/window_close_requests.dart';
import 'package:shell/window/provider/window_manager/matching_utils.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/window/provider/window_preview_image.dart';
import 'package:shell/window/provider/window_provider.mixin.dart';
import 'package:shell/window/widget/window_open_transition.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'application_tile_state.g.dart';

/// Storage key under which an application tile's state is persisted.
String applicationTileStorageKey(ApplicationTileId windowId) =>
    'persistent_window_${windowId.uuid}';

/// A tile that survives compositor restarts, unless it is not persistent.
///
/// Identity & persistence rules that make it distinct from native windows:
///
/// - `properties.appId` is the **desktop entry id** recorded at creation and
///   never overwritten by whatever the currently displayed native window
///   reports — helper surfaces ("steamwebhelper", dialogs) would otherwise
///   corrupt the tile's identity and make relaunching impossible. The other
///   identity fields (title, class, startup id, pid) follow the displayed
///   window, so a tile remembers the tab it last showed and a relaunch matches
///   it again even after the window closed.
/// - Display-mode preferences persist like `displayMode` and are re-applied
///   to whatever native window becomes displayed.
/// - What is written of a private tile is its application, its place, its
///   options and the bookmark it was launched on: see `_withoutTraces`. In
///   memory it is a tile like any other while its application is open.
/// - `build` restores without a window: `metaWindowId` and what the source
///   keeps of a launch (see [TileSource]) are runtime-only, cleared on boot.
@riverpod
@JsonPersist()
class ApplicationTileState extends _$ApplicationTileState
    with WindowProviderMixin<ApplicationTile> {
  String get _persistKey => applicationTileStorageKey(windowId);

  /// Whether the session is being torn down (logout/reboot/shutdown).
  ///
  /// Window-loss and title-change events during teardown are transient: the
  /// last complete resume context must survive into the next session.
  bool get _isSessionLeaving =>
      ref.read(sessionGuardProvider.notifier).isLeaving;

  Timer? _resumeTimeoutTimer;

  /// The resume launch this tile is waiting on, and its events.
  LaunchHandle? _launch;
  StreamSubscription<LaunchEvent>? _launchEvents;

  /// Ends everything that follows an in-flight resume: its timeout and its
  /// launch's events. The application itself is left running.
  /// Desktop ids of the application carrying out the launch this tile still
  /// waits on for its first window (Steam starting a game), or null.
  ///
  /// Steam's "Launching..." dialog shown during the wait belongs to this
  /// tile, see `MatchingEngine.steamLaunchingDialogTileFor`.
  Set<String>? get awaitedLaunchCarrier =>
      _client?.isWaitingForSurface == true && state.metaWindowId == null
      ? _launch?.carriedOutBy
      : null;

  ClientSource? get _client => state.client;

  /// Applies [update] to the client the tile holds; a native tile has none.
  void _updateClient(ClientSource Function(ClientSource client) update) {
    state = _withClient(state, update);
  }

  void _stopResumeTracking() {
    _resumeTimeoutTimer?.cancel();
    _resumeTimeoutTimer = null;
    unawaited(_launchEvents?.cancel());
    _launchEvents = null;
    _launch?.cancel();
    _launch = null;
  }

  /// Whether the tile displayed a window since its application last started:
  /// a launch that never showed one keeps its tile, whose logs say why.
  bool _hasShownWindow = false;

  /// Whether the shell asked the last displayed window to close: the
  /// application is not replacing it, even if it goes on in the background.
  bool _isCloseRequested = false;

  /// The dialogs a tile that is to leave still waits for.
  ProviderSubscription<ISet<DialogWindowId>>? _remainingDialogs;

  /// Whether [removeWindow] ran: the state may outlive it for a moment.
  bool _isRemoved = false;

  /// Whether a shell-requested close is waiting for a fresh process snapshot.
  ///
  /// The snapshot is what records a foreground program that exited since the
  /// last poll (the user quit `htop` and closed the tile straight away).
  bool _closing = false;

  /// A resume that has not produced a window by then is shown as retryable.
  static const _resumeTimeout = Duration(seconds: 25);

  /// How long a resume whose launcher handed off keeps waiting.
  ///
  /// The window now comes from a process this tile cannot observe (a Steam
  /// game syncs its saves and prepares Proton first), so it gets longer than
  /// [_resumeTimeout] before it is shown as retryable.
  static const _handedOffResumeTimeout = Duration(minutes: 2);

  /// How long a launch whose scope ended without a window still waits, for a
  /// running instance it may have handed the launch to.
  @visibleForTesting
  static Duration scopeEndGrace = const Duration(seconds: 5);

  @override
  ApplicationTile build(ApplicationTileId windowId) {
    persist(
      key: _persistKey,
      ref.watch(persistentStorageStateProvider).requireValue,
      encode: (tile) => jsonEncode(tile.private ? _withoutTraces(tile) : tile),
      options: const StorageOptions(cacheTime: StorageCacheTime.unsafe_forever),
    );
    ref.onDispose(_stopResumeTracking);

    if (stateOrNull != null) {
      initialize(
        state.copyWith(
          metaWindowId: null,
          source: switch (state.source) {
            final ClientSource client => client.copyWith(
              pid: null,
              isWaitingForSurface: false,
              resumeTimedOut: false,
            ),
            final NativeSource native => native.copyWith(isOpen: false),
          },
        ),
      );
      return state;
    }
    throw Exception('ApplicationTileState $windowId not yet initialized');
  }

  Future<void> deletePersistedState() async {
    final storage = ref.read(persistentStorageStateProvider).requireValue;
    ref.onDispose(() {
      storage.delete(_persistKey);
    });
    dispose();
  }

  /// Resumes the tile with its saved working directory, arguments and
  /// documents (or its custom exec).
  ///
  /// The launch-waiting visual state below covers the window-empty handoff
  /// period: until the application presents its first surface, the tile
  /// displays the execution logs instead of an empty card, and the match
  /// bonus lets this tile adopt the first surface to arrive. Sibling tiles of
  /// the same application group are armed as gather candidates too, so a
  /// multi-window application fills them from one launch.
  @override
  Future<Process?> launchSelf() async {
    final ClientSource client;
    switch (state.source) {
      case NativeSource():
        // The shell draws the application itself: nothing to start, and the
        // tile reopens on its exact saved state.
        openNative();
        return null;
      case final ClientSource source:
        client = source;
    }
    final home = Platform.environment['HOME'];
    final entry = client.customExec == null
        ? await ref.read(
            localizedDesktopEntryForIdProvider(state.properties.appId).future,
          )
        : null;
    if (!ref.mounted) {
      return null;
    }
    final plan = buildResumeLaunchPlan(
      context: client.resumeContext,
      customExec: client.customExec,
      execTemplate:
          entry?.desktopEntry.entries[DesktopEntryKey.exec.string]?.value,
      entryName: entry?.entries[DesktopEntryKey.name.string],
      entryIcon: entry?.entries[DesktopEntryKey.icon.string],
      homeDirectory: home,
      appId: state.properties.appId,
      savedTitle: state.properties.title,
      environment: Platform.environment,
    );
    if (plan == null) {
      matchingLog.info(
        'Cannot launch tile $windowId: no custom exec, no usable desktop '
        'entry and no saved command',
      );
      return null;
    }

    final launch = await ref
        .read(appLaunchProvider.notifier)
        .launch(
          plan.config,
          forWindowId: state.windowId,
          scope: plan.scope,
          carriedOutBy: plan.carriedOutBy,
        );
    final process = launch.process;
    if (!ref.mounted) {
      launch.cancel();
      return process;
    }

    _stopResumeTracking();
    _hasShownWindow = false;
    // The tracked launch outlives the window: once it ends, no other window
    // can come (see [_leaveOnceClosed]).
    unawaited(process.exitCode.then((_) => _leaveOnceClosed()));
    _updateClient(
      (client) => client.copyWith(
        resumeContext: plan.context.copyWith(
          capturedAt: plan.context.capturedAt ?? DateTime.now(),
        ),
        isWaitingForSurface: true,
        resumeTimedOut: false,
        pid: process.pid,
      ),
    );
    // The pid is the launcher's (systemd-run); multi-process apps report
    // other pids from their own windows. It is a weak match signal, the
    // waiting bonus is the strong one.
    waitForSurface(process.pid);
    _launch = launch;
    // A launch another application carries out may first have to start it
    // (Steam logging in, updating): it is handed off from the start.
    _resumeTimeoutTimer = Timer(
      launch.handsOff ? _handedOffResumeTimeout : _resumeTimeout,
      _onResumeTimeout,
    );
    _launchEvents = launch.events.listen(
      (event) => _onLaunchEvent(launch, event),
    );
    return process;
  }

  /// Shows what happens to [launch] on the tile while it waits for a window.
  ///
  /// Only the waiting state lives here: the attribution of the launch's
  /// windows is [AppLaunch]'s, and ends with the same exit. The tile may have
  /// been removed (or its notifier rebuilt) while the launch ran, and a retry
  /// may have replaced it, so only the current launch of a mounted tile
  /// counts.
  void _onLaunchEvent(LaunchHandle launch, LaunchEvent event) {
    if (!ref.mounted || !identical(_launch, launch)) return;
    switch (event) {
      case LaunchExited(:final exitCode):
        matchingLog.info('Launch of tile $windowId exited with code $exitCode');
        if (event.isClean && _client?.isWaitingForSurface == true) {
          // A clean exit before any window is a hand-off, not the end of the
          // launch: the application went on elsewhere, and its window is
          // still to come. Ending the wait here would put the idle launcher
          // back while the application is starting.
          matchingLog.info(
            'Launch of tile $windowId handed off; waiting for its window',
          );
          _resumeTimeoutTimer?.cancel();
          _resumeTimeoutTimer = null;
          // Once the application's unit is there, it is running: its end,
          // not a timeout, decides. Until then the launcher may still be
          // preparing it (Steam syncs saves, processes shaders, asks the user
          // to pick a launch option).
          if (!launch.unitStarted) {
            _resumeTimeoutTimer = Timer(
              _handedOffResumeTimeout,
              _onResumeTimeout,
            );
          }
          return;
        }
        _stopResumeTracking();
        _updateClient((client) => client.copyWith(isWaitingForSurface: false));
      case LaunchUnitStarted(:final unit):
        // The application really started: the timeout no longer applies, and
        // a tile that already gave up waits again (the user answered a slow
        // launcher prompt).
        matchingLog.info('Launch of tile $windowId started in $unit');
        _resumeTimeoutTimer?.cancel();
        _resumeTimeoutTimer = null;
        if (state.metaWindowId == null && _client?.resumeTimedOut == true) {
          _updateClient(
            (client) => client.copyWith(
              isWaitingForSurface: true,
              resumeTimedOut: false,
            ),
          );
        }
      case LaunchUnitEnded(:final unit):
        if (state.metaWindowId != null ||
            _client?.isWaitingForSurface != true) {
          return;
        }
        matchingLog.info(
          'Launch of tile $windowId left $unit before any window',
        );
        // The application quit or crashed on start. A single-instance
        // application can also start in a unit of its own, hand the launch to
        // its running instance and leave, that instance's window still to
        // come: give it a moment before showing the failure.
        _resumeTimeoutTimer?.cancel();
        _resumeTimeoutTimer = Timer(scopeEndGrace, _onResumeTimeout);
    }
  }

  void _onResumeTimeout() {
    _resumeTimeoutTimer = null;
    if (!ref.mounted || _client?.isWaitingForSurface != true) {
      return;
    }
    if (state.metaWindowId != null) {
      return;
    }
    matchingLog.warning(
      'Resume of tile $windowId produced no window in time; keeping the saved '
      'context',
    );
    _updateClient(
      (client) =>
          client.copyWith(isWaitingForSurface: false, resumeTimedOut: true),
    );
  }

  /// Captures process facts into the tile's resume context.
  void captureResumeContext(ProcessInfoMessage? info) {
    final client = _client;
    if (_isSessionLeaving || info == null || client == null || state.private) {
      return;
    }
    final ownsCommand = ref
        .read(processCommandOwnersProvider.notifier)
        .owns(info, state.windowId, state.metaWindowId);
    final captured = captureResumeContextFromProcessInfo(info);
    final next = captured == null || ownsCommand
        ? captured
        : withForeignCommand(captured, saved: client.resumeContext);
    if (next == null || sameResumeContext(client.resumeContext, next)) {
      return;
    }
    _updateClient((client) => client.copyWith(resumeContext: next));
  }

  void _captureFromPid(int? pid) {
    if (pid == null || pid <= 0) {
      return;
    }
    captureResumeContext(
      ref.read(processInfoStateProvider.notifier).forPid(pid),
    );
  }

  /// Retries a failed or timed-out resume without duplicating a live launch.
  Future<void> retryResume() async {
    ref.read(appLaunchProvider.notifier).cancelPendingLaunch(state.windowId);
    _stopResumeTracking();
    _updateClient(
      (client) =>
          client.copyWith(isWaitingForSurface: false, resumeTimedOut: false),
    );
    await launchSelf();
  }

  /// Clears the saved resume context and title, keeping the tile itself.
  void forgetResumeContext() {
    ref.read(appLaunchProvider.notifier).cancelPendingLaunch(state.windowId);
    _stopResumeTracking();
    state = _withClient(
      state.copyWith(properties: state.properties.copyWith(title: null)),
      (client) => client.copyWith(
        resumeContext: null,
        isWaitingForSurface: false,
        resumeTimedOut: false,
      ),
    );
  }

  void setCustomExec(String? exec) {
    _updateClient((client) => client.copyWith(customExec: exec));
  }

  /// Sets how the tile shows its window. A native application is always
  /// maximized: the other modes only make sense for a client.
  void setDisplayMode(DisplayMode mode) {
    if (_client == null) {
      return;
    }
    _updateClient((client) => client.copyWith(displayMode: mode));
    updateMetaWindowDisplayMode();
    // Neither shows a dialog area: what was open over the window takes a
    // place of its own.
    if (mode == DisplayMode.floating || mode == DisplayMode.game) {
      unawaited(ref.read(hostedTilesProvider.notifier).releaseAll(windowId));
    }
  }

  void updateMetaWindowDisplayMode() {
    final metaWindowId = state.metaWindowId;
    if (metaWindowId == null) return;

    final metaWindowNotifier = ref.read(
      metaWindowStateProvider(metaWindowId).notifier,
    );

    // Gaming mode owns its own transition: the overlay resizes the window to
    // the monitor's logical size and only then requests fullscreen, so the
    // configure that carries the fullscreen state already has the final size.
    // Requesting fullscreen here, before that resize, latches Chromium to the
    // tile size (the meta window has no `currentOutput` yet at this point).
    if (state.displayMode == DisplayMode.game) {
      syncDialogDisplayModes();
      return;
    }

    final metaDisplayMode = switch (state.displayMode) {
      DisplayMode.maximized => MetaWindowDisplayMode.maximized,
      DisplayMode.fullscreen => MetaWindowDisplayMode.fullscreen,
      DisplayMode.floating => MetaWindowDisplayMode.floating,
      DisplayMode.game => MetaWindowDisplayMode.fullscreen,
    };

    unawaited(
      metaWindowNotifier.patch(
        MetaWindowPatchMessage.updateDisplayMode(
          id: metaWindowId,
          value: metaDisplayMode,
        ),
      ),
    );
    syncDialogDisplayModes();
  }

  /// Mirrors the tile's presentation onto its attached dialogs.
  ///
  /// Tiled dialogs keep `maximized`; only a floating tile puts its dialogs in
  /// floating mode. This is what makes `configure_request` accept their
  /// client-requested positions without changing the dialog area of the other
  /// modes.
  void syncDialogDisplayModes() {
    final dialogIds = ref.read(dialogSetForWindowProvider(windowId));
    for (final dialogId in dialogIds) {
      final MetaWindowId metaWindowId;
      try {
        metaWindowId = ref
            .read(dialogWindowStateProvider(dialogId))
            .metaWindowId;
      } on Object {
        continue;
      }
      try {
        final notifier = ref.read(
          metaWindowStateProvider(metaWindowId).notifier,
        );
        unawaited(
          notifier.patch(
            MetaWindowPatchMessage.updateDisplayMode(
              id: metaWindowId,
              value: dialogMetaWindowDisplayMode(state.displayMode),
            ),
          ),
        );
      } on Object {
        // The dialog's meta window may have been torn down between the two
        // reads; the next routing pass will settle it.
      }
    }
  }

  /// Binds or clears this tile's last-frame preview for [metaWindowId] in the
  /// compositor, which persists the frame when the window goes away. Completes
  /// once the compositor handled it.
  Future<void> _setWindowPreview(
    MetaWindowId metaWindowId, {
    required bool attach,
  }) => ref
      .read(platformManagerProvider.notifier)
      .request(
        WindowPreviewRequest(
          message: WindowPreviewMessage(
            metaWindowId: metaWindowId,
            applicationTileId: windowId.uuid,
            attach: attach,
          ),
        ),
      );

  /// Whether the tile's last frame may be stored, by the compositor or the
  /// shell: never for a private tile, nor for one that is not persistent,
  /// which shows no placeholder once closed.
  bool get keepsPreview => state.persistent && !state.private;

  /// What is written of the private [tile]: nothing that says what was done
  /// in it.
  ApplicationTile _withoutTraces(ApplicationTile tile) {
    final native = tile.native;
    final kept = native == null ? null : _privateStart(native);
    return tile.copyWith(
      properties: WindowProperties(
        appId: tile.properties.appId,
        title: kept == null
            ? null
            : nativeTitle(kept, ref.read(shellLocalizationsProvider)),
      ),
      source: switch (tile.source) {
        final ClientSource client => client.copyWith(resumeContext: null),
        final NativeSource native => native.copyWith(state: kept!),
      },
    );
  }

  /// What a private native tile opens on again: the bookmark it was launched
  /// on, else its application's first screen.
  static NativeState _privateStart(NativeSource native) =>
      nativeStateWithPrivacy(
        native.launchedOn ??
            nativeApplicationOf(
              native.state,
            ).initialState(home: Platform.environment['HOME'] ?? '/'),
        private: true,
      );

  /// Sets whether the tile is private. Once it is, what was saved of it is
  /// erased; once it no longer is, saving starts from what it then shows.
  ///
  /// What is open over the tile follows it.
  void setPrivate({required bool private}) {
    if (state.private == private) {
      return;
    }
    // Written as it changes: a private tile, without its traces.
    state = _withClient(
      state.copyWith(private: private),
      // Closed, it has nothing left to resume.
      (client) => private && !state.isOpen && !client.isWaitingForSurface
          ? client.copyWith(resumeContext: null)
          : client,
    );
    final metaWindowId = state.metaWindowId;
    if (private && _client != null && metaWindowId == null) {
      _forgetTitle();
    }
    final preview = metaWindowId == null
        ? Future<void>.value()
        : _setWindowPreview(metaWindowId, attach: keepsPreview);
    if (private) {
      _deleteWindowPreview(preview);
      ref.read(notificationManagerProvider.notifier).makePrivate(windowId);
    } else {
      unawaited(preview);
    }
    if (state.source case NativeSource(state: final nativeState)) {
      updateNativeState(nativeState);
      nativeApplicationOf(
        nativeState,
      ).onPrivacyChanged(ref, windowId, nativeState, private: private);
    }
    ref
        .read(hostedTilesProvider.notifier)
        .setPrivate(windowId, private: private);
  }

  /// A private tile that is closed says nothing of what it showed.
  void _forgetTitle() => state = state.copyWith(
    properties: state.properties.copyWith(title: null),
  );

  /// Sets whether the tile stays once its application is closed. A tile
  /// already closed stays until its application is opened and closed again,
  /// or the session ends.
  void setPersistent({required bool persistent}) {
    if (state.persistent == persistent) {
      return;
    }
    state = state.copyWith(persistent: persistent);
    if (state.metaWindowId case final metaWindowId?) {
      unawaited(_setWindowPreview(metaWindowId, attach: keepsPreview));
    }
  }

  /// Removes the tile's preview files, once nothing writes them any more.
  void _deleteWindowPreview(Future<void> detached) {
    final Directory directory;
    try {
      directory = ref.read(windowPreviewDirectoryProvider);
    } on Object {
      return;
    }
    final files = [
      File(windowPreviewPath(windowId, directory)),
      File(windowPreviewLayoutPath(windowId, directory)),
    ];
    // After the compositor dropped the binding: until then, the window
    // closing could still write the preview. A preview written anyway is
    // swept at the next start.
    unawaited(
      detached.catchError((_) {}).whenComplete(() {
        for (final file in files) {
          try {
            if (file.existsSync()) {
              file.deleteSync();
            }
          } on Object {
            // The preview is a cache: failing to remove it leaves a small,
            // frosted file for the next start's sweep.
          }
        }
        if (ref.mounted) {
          ref.invalidate(windowPreviewImageProvider(windowId));
        }
      }),
    );
  }

  @override
  void onCurrentlyDisplayedMetaWindowChanged(MetaWindowId? metaWindowId) {
    final previous = state.metaWindowId;
    if (_isSessionLeaving) {
      // The session is ending: applications are being terminated and their
      // windows disappear. Do not adopt a title/pid from that teardown, and do
      // not touch the saved resume context. The runtime window reference is
      // still dropped, so a cancelled shutdown does not leave the tile
      // pointing at a destroyed window.
      if (metaWindowId == null && state.metaWindowId != null) {
        state = _withClient(
          state.copyWith(metaWindowId: null),
          (client) => client.copyWith(isWaitingForSurface: false),
        );
      }
      return;
    }
    if (previous != null && previous != metaWindowId) {
      unawaited(_setWindowPreview(previous, attach: false));
    }
    if (metaWindowId != null && keepsPreview) {
      unawaited(_setWindowPreview(metaWindowId, attach: true));
    }
    if (metaWindowId == null) {
      // The native window is gone: drop the reference so the tile falls back
      // to its placeholder. Keeping it would make MetaSurfaceWidget read the
      // destroyed MetaWindowState (and updateMetaWindowDisplayMode patch it).
      state = _withClient(
        state.copyWith(metaWindowId: null),
        (client) => client.copyWith(
          isWaitingForSurface: false,
          resumeContext: state.private ? null : client.resumeContext,
        ),
      );
      if (state.private && _client != null) {
        _forgetTitle();
      }
      updateMetaWindowDisplayMode();
      return;
    }
    _hasShownWindow = true;
    _isCloseRequested = false;
    final metaWindow = ref.read(metaWindowStateProvider(metaWindowId));
    _stopResumeTracking();
    // The application is shown: it is no longer starting once its window
    // has cross-faded in over the logs, which stay beneath meanwhile.
    final startingTiles = ref.read(startingTilesProvider.notifier);
    if (ref.read(startingTilesProvider).containsKey(windowId)) {
      Timer(windowOpenTransitionDuration, () => startingTiles.done(windowId));
    }
    // Keep the appId defined by the desktop entry: the displayed native window
    // may belong to a helper process with a different or unknown app id. The
    // other identity fields follow the displayed window so the stored title
    // tracks what the tile actually shows (used by the next burst and by the
    // relaunch matching).
    state = _withClient(
      state.copyWith(
        metaWindowId: metaWindowId,
        properties: state.properties.copyWith(
          title: state.source is NativeSource
              ? state.properties.title
              : metaWindow.title,
          windowClass: metaWindow.windowClass,
          startupId: metaWindow.startupId,
          pid: metaWindow.pid,
        ),
      ),
      (client) => client.copyWith(
        isWaitingForSurface: false,
        resumeTimedOut: false,
        pid: metaWindow.pid,
      ),
    );
    updateMetaWindowDisplayMode();
    _captureFromPid(metaWindow.pid);
  }

  @override
  void onMetaWindowDisplayedPropertiesChanged(MetaWindow metaWindow) {
    if (_isSessionLeaving) {
      return;
    }
    // Keep the appId defined by the desktop entry: the displayed native window
    // may belong to a helper process with a different or unknown app id. The
    // stored title is the durable identity persisted across shell restarts: a
    // generic startup title (the application name before the renderer
    // restored the workspace) never replaces a specific one, so a restart in
    // the middle of a restore still finds the right tile. The tab renders the
    // live window title instead.
    state = state.copyWith(
      properties: state.properties.copyWith(
        title:
            state.source is NativeSource ||
                isGenericTitle(metaWindow.title, state.properties.title)
            ? state.properties.title
            : metaWindow.title,
        windowClass: metaWindow.windowClass,
        startupId: metaWindow.startupId,
        pid: metaWindow.pid,
      ),
    );
    _captureFromPid(metaWindow.pid);
  }

  @override
  void onMetaWindowRemoved(MetaWindowId metaWindowId) {
    if (metaWindowId == state.metaWindowId) {
      _isCloseRequested = ref
          .read(metaWindowStateProvider(metaWindowId).notifier)
          .closeRequested;
    }
    super.onMetaWindowRemoved(metaWindowId);
    unawaited(_leaveOnceClosed());
  }

  /// Removes a tile that is not persistent once its application is closed:
  /// the launch is over, or the shell asked the window to close. Until then,
  /// the application may be replacing its window (a splash handing over).
  ///
  /// Its dialogs are part of the application: the last one closes it.
  Future<void> _leaveOnceClosed() async {
    if (!ref.mounted || state.persistent) {
      return;
    }
    // Lets a dialog that was the application's real window take the place of
    // the one that left first (`WindowProviderMixin` promotes it).
    await Future<void>.delayed(Duration.zero);
    if (!ref.mounted ||
        _isRemoved ||
        state.persistent ||
        state.isOpen ||
        !_hasShownWindow ||
        _isSessionLeaving) {
      return;
    }
    if (!_isCloseRequested &&
        ref.read(appLaunchProvider.notifier).hasLiveLaunch(windowId)) {
      return;
    }
    final dialogs = dialogSetForWindowProvider(windowId);
    if (ref.read(dialogs).isNotEmpty) {
      _remainingDialogs ??= ref.listen(dialogs, (_, remaining) {
        if (remaining.isEmpty) {
          _remainingDialogs?.close();
          _remainingDialogs = null;
          unawaited(_leaveOnceClosed());
        }
      });
      return;
    }
    removeWindow();
  }

  /// The user is done with a launch that failed: a tile that is not
  /// persistent leaves; another goes back to its placeholder.
  void dismissFailedLaunch() {
    if (state.persistent) {
      ref.read(startingTilesProvider.notifier).done(windowId);
    } else {
      removeWindow();
    }
  }

  /// Opens a native tile on its saved state.
  void openNative() {
    if (state.source case final NativeSource native when !native.isOpen) {
      state = state.copyWith(source: native.copyWith(isOpen: true));
    }
  }

  /// Replaces the saved state of a native tile; the tile's title follows it,
  /// so the tab and the placeholder name what the tile shows.
  ///
  /// Whether it is private is the tile's to say, not the application's.
  void updateNativeState(NativeState nativeState) {
    final next = nativeStateWithPrivacy(nativeState, private: state.private);
    if (state.source case final NativeSource native when native.state != next) {
      state = state.copyWith(
        source: native.copyWith(state: next),
        properties: state.properties.copyWith(
          title: nativeTitle(next, ref.read(shellLocalizationsProvider)),
        ),
      );
    }
  }

  /// Closes the open native tile, once its application lets it (see
  /// `NativeApplication.confirmClose`).
  Future<void> _closeNativeWhenConfirmed() async {
    if (state.source case NativeSource(state: final nativeState)) {
      final confirmed = await nativeApplicationOf(
        nativeState,
      ).confirmClose(ref, windowId);
      if (confirmed && ref.mounted) {
        _closeNative();
      }
    }
  }

  /// Back to the placeholder, on the state it had; a private tile, on what it
  /// was launched on.
  /// The tile captures its last frame on the request, before the application
  /// is torn down.
  void _closeNative() {
    if (state.source case final NativeSource native when native.isOpen) {
      ref.read(windowCloseRequestsProvider(windowId).notifier).request();
      // Closed before the window it waited for came.
      ref.read(startingTilesProvider.notifier).done(windowId);
      final app = nativeApplicationOf(native.state);
      app.onClose(ref, windowId, native.state);
      state = state.copyWith(source: native.copyWith(isOpen: false));
      if (state.private) {
        updateNativeState(_privateStart(native));
      }
      // Shown over another tile, it has no placeholder to go back to; not
      // persistent, it does not go back to it.
      final hostedTiles = ref.read(hostedTilesProvider.notifier);
      bool leaves() =>
          !state.persistent || hostedTiles.hostOf(windowId) != null;
      if (leaves()) {
        scheduleMicrotask(() {
          if (ref.mounted && !_isRemoved && leaves()) {
            removeWindow();
          }
        });
      }
    }
  }

  /// Closes the open native tile even though its application asked first.
  void confirmNativeClose() => _closeNative();

  @override
  void closeWindow({bool forceRemove = false}) {
    // Close the dialogs first: a tile with no displayed window still owns
    // them, and removing the tile below would otherwise leave them dangling.
    for (final dialogWindowId in ref.read(
      dialogSetForWindowProvider(windowId),
    )) {
      ref
          .read(dialogWindowStateProvider(dialogWindowId).notifier)
          .closeWindow();
    }
    if (forceRemove) {
      ref.read(hostedTilesProvider.notifier).closeAll(windowId);
    }
    if (state.source case NativeSource(isOpen: true)) {
      if (!forceRemove) {
        unawaited(_closeNativeWhenConfirmed());
        return;
      }
      _closeNative();
    }
    if (state.metaWindowId == null) {
      removeWindow();
      return;
    }
    if (forceRemove) {
      _requestClose(forceRemove: true);
      return;
    }
    if (_closing) {
      return;
    }
    _closing = true;
    unawaited(_captureThenClose());
  }

  /// Refreshes the resume context before asking the window to close.
  ///
  /// The periodic capture can be up to two seconds stale. Without this, a
  /// foreground program that just exited (the user quit `htop` and closed the
  /// tile immediately) is still the saved program, and the next resume repeats
  /// it instead of starting at the shell prompt.
  Future<void> _captureThenClose() async {
    try {
      await _captureLatestProcessFacts();
    } finally {
      _closing = false;
    }
    if (!ref.mounted || state.metaWindowId == null) {
      return;
    }
    _requestClose(forceRemove: false);
  }

  Future<void> _captureLatestProcessFacts() async {
    final pid = state.properties.pid;
    if (pid == null || pid <= 0) {
      return;
    }
    try {
      final info = await ref
          .read(platformManagerProvider.notifier)
          .fetchProcessInfo(pid);
      if (!ref.mounted || info == null) {
        return;
      }
      ref.read(processInfoStateProvider.notifier).set(info);
      captureResumeContext(info);
    } on Object catch (error, stackTrace) {
      // Closing must not depend on the snapshot: the window is going away.
      matchingLog.fine(
        'Resume capture before close failed: $error',
        error,
        stackTrace,
      );
    }
  }

  /// Sends the close request the tile's frame capture hangs off.
  void _requestClose({required bool forceRemove}) {
    // Before the request reaches the client: the tile captures the frame the
    // closing window wraps back into the placeholder with.
    ref.read(windowCloseRequestsProvider(windowId).notifier).request();
    super.closeWindow();
    if (forceRemove) {
      removeWindow();
    }
  }

  @override
  void removeWindow() {
    _isRemoved = true;
    _stopResumeTracking();
    if (state.source case NativeSource(state: final nativeState)) {
      nativeApplicationOf(nativeState).onRemove(ref, windowId);
    }
    // The tile is going away: stop the compositor from writing a preview for
    // a window it still displays.
    final displayed = state.metaWindowId;
    final detached = displayed == null
        ? Future<void>.value()
        : _setWindowPreview(displayed, attach: false);
    _deleteWindowPreview(detached);
    // A tile removed while its launch has not produced a window cancels that
    // launch (see [AppLaunch.cancelPendingLaunch]); a tile that showed a window
    // is not "pending" and is left to close through its window.
    ref.read(appLaunchProvider.notifier).cancelPendingLaunch(state.windowId);
    final hostedTiles = ref.read(hostedTilesProvider.notifier)
      ..forget(windowId);
    final workspaceId = ref.read(windowWorkspaceMapProvider).get(windowId);
    if (workspaceId != null) {
      final workspace = ref.read(workspaceStateProvider(workspaceId).notifier);
      if (hostedTiles.isHost(windowId)) {
        // What is open over the tile takes its place before it goes.
        unawaited(
          hostedTiles
              .releaseAll(windowId)
              .then((_) => workspace.removeWindow(windowId)),
        );
      } else {
        workspace.removeWindow(windowId);
      }
    }
    ref.read(windowManagerProvider.notifier).removeWindow(state.windowId);
    deletePersistedState();
  }
}

/// Access to [ApplicationTileState] for keepAlive providers.
///
/// riverpod_lint flags keepAlive providers that use auto-dispose ones, but it
/// cannot see a `ref.keepAlive()` link taken by hand. The state pins itself with one from `initialize` until `dispose`
/// ([WindowProviderMixin]), so reading it from a keepAlive provider is safe.
/// Only add accessors here for that reason: route anything else through
/// `ref` so the lint keeps checking it.
extension ApplicationTileStateAccess on Ref {
  ApplicationTile readApplicationTile(ApplicationTileId id) =>
      read(applicationTileStateProvider(id));

  ApplicationTileState applicationTileNotifier(ApplicationTileId id) =>
      read(applicationTileStateProvider(id).notifier);

  ProviderSubscription<ApplicationTile> listenApplicationTile(
    ApplicationTileId id,
    void Function(ApplicationTile? previous, ApplicationTile next) listener, {
    void Function(Object error, StackTrace stackTrace)? onError,
  }) => listen(applicationTileStateProvider(id), listener, onError: onError);
}

/// [tile] with [update] applied to the client it holds; a native tile has
/// none, and comes back unchanged.
ApplicationTile _withClient(
  ApplicationTile tile,
  ClientSource Function(ClientSource client) update,
) => switch (tile.source) {
  final ClientSource client => tile.copyWith(source: update(client)),
  NativeSource() => tile,
};
