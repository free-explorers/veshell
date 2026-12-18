import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_popup_state.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/meta_window/provider/meta_window_window_map.dart';
import 'package:shell/meta_window/provider/process_info_state.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/platform/model/event/meta_window_patches/meta_window_patches.serializable.dart';
import 'package:shell/platform/model/event/platform_event.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/matching_decision.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/ephemeral_window_state.dart';
import 'package:shell/window/provider/window_manager/matching_decision_recorder.dart';
import 'package:shell/window/provider/window_manager/matching_engine.dart';
import 'package:shell/window/provider/window_manager/matching_utils.dart';
import 'package:shell/window/provider/window_manager/title_reassociation.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/window/provider/window_navigation.dart';
import 'package:shell/window/provider/window_provider.mixin.dart';

part 'meta_window_manager.g.dart';

@Riverpod(keepAlive: true)
class MetaWindowManager extends _$MetaWindowManager {
  final Map<MetaWindowId, ProviderSubscription<bool>> _mappedSubscriptions = {};
  final Map<MetaWindowId, DateTime> _mappedAt = {};

  // Creations whose [MetaWindowState.create] is still awaiting (the desktop
  // entry lookup). If a removal arrives meanwhile, the window must be
  // destroyed as soon as the creation completes instead of being revived.
  final Set<MetaWindowId> _pendingCreated = {};
  final Set<MetaWindowId> _removedWhilePending = {};

  // Windows the user asked for while their creation was still awaiting: the
  // compositor flags a window it focused moments after creating it, and the
  // flag must survive until the window is known.
  final Set<MetaWindowId> _navigationRequestedWhilePending = {};

  // Fed by [onMetaWindowMapped], see [openedWithoutOrigin].
  final _openedWithoutOrigin = StreamController<MetaWindowId>.broadcast();

  /// The windows that opened without saying where from (no client parent, no
  /// activation relation) and outside a launch made from the shell. They may
  /// land on a tile out of view, so the notification manager announces them
  /// there. Splashes and dialogs (fixed-size, modal) are left out.
  Stream<MetaWindowId> get openedWithoutOrigin => _openedWithoutOrigin.stream;

  // Popups created through onNewMetaPopup, tracked so a patch or removal
  // racing past the creation event cannot mount the uninitialized provider.
  final Set<String> _popupIds = {};

  // Dialogs currently being promoted out to a game-mode tile so repeated
  // fullscreen/geometry patches cannot trigger duplicate extractions.
  final Set<MetaWindowId> _extractingToGameTile = {};

  @override
  ISet<MetaWindowId> build() {
    final platformEvents = ref.watch(platformManagerProvider);
    final platformSubscription = platformEvents.listen((next) {
      if (next case final MetaWindowCreatedEvent event) {
        onNewMetaWindow(event);
      }
      if (next case final MetaWindowPatchEvent event) {
        final patch = event.message;
        if (!state.contains(patch.id)) {
          if (patch is UpdateNavigationRequested &&
              _pendingCreated.contains(patch.id)) {
            if (patch.value) {
              _navigationRequestedWhilePending.add(patch.id);
            } else {
              _navigationRequestedWhilePending.remove(patch.id);
            }
            return;
          }
          geometryLog.warning('window patch $patch dropped for unknown window');
          return;
        }
        ref.metaWindowNotifier(patch.id).patch(patch, propagate: false).then((
          _,
        ) {
          // A parent/modal/activation hint can arrive after the window was
          // already matched (Electron sets them late). Re-route it
          // as a dialog
          // while it is still inside its settle window.
          if (patch is UpdateParent ||
              patch is UpdateIsModal ||
              patch is UpdateActivatedBy) {
            _maybeRerouteAsDialog(patch.id);
          }
          if ((patch is UpdateIsFullscreen && patch.value) ||
              patch is UpdateGeometry) {
            _maybePromoteFullscreenDialog(patch.id);
          }
          if (patch is UpdateNavigationRequested && patch.value) {
            _navigateIfRequested(patch.id);
          }
        });
      }
      if (next case final MetaWindowRemovedEvent event) {
        onMetaWindowRemoved(event.message.id);
      }
      if (next case final ProcessInfoEvent event) {
        ref.read(processInfoStateProvider.notifier).set(event.message);
      }
      if (next case final MetaPopupCreatedEvent event) {
        onNewMetaPopup(event);
      }
      if (next case final MetaPopupPatchEvent event) {
        if (!_popupIds.contains(event.message.id)) {
          geometryLog.warning(
            'popup patch dropped for unknown popup ${event.message.id}',
          );
          return;
        }
        ref
            .metaPopupNotifier(event.message.id)
            .patch(event.message, propagate: false);
      }
      if (next case final MetaPopupRemovedEvent event) {
        onMetaPopupRemoved(event.message.id);
      }
    });
    ref.onDispose(platformSubscription.cancel);

    // A window the user asked for as it opened is flagged before the shell
    // matched it to its tile: navigate to it once it is.
    ref.listen(metaWindowWindowMapProvider, (previous, next) {
      for (final metaWindowId in next.keys) {
        if (previous?.containsKey(metaWindowId) ?? false) continue;
        _navigateIfRequested(metaWindowId);
      }
    });

    return <MetaWindowId>{}.lock;
  }

  /// Brings [metaWindowId]'s window into view if the user asked for it
  /// ([MetaWindow.navigationRequested]) and it has a tile, then clears the
  /// flag, on the compositor too. Without a tile yet, the flag waits for the
  /// match.
  void _navigateIfRequested(MetaWindowId metaWindowId) {
    if (!state.contains(metaWindowId)) return;
    if (!ref.readMetaWindow(metaWindowId).navigationRequested) return;
    final windowId = ref.read(metaWindowWindowMapProvider)[metaWindowId];
    if (windowId == null) return;
    navigationLog.info('Navigating to $windowId, which the user asked for');
    bringWindowIntoView(ref, windowId);
    unawaited(
      ref
          .metaWindowNotifier(metaWindowId)
          .patch(UpdateNavigationRequested(id: metaWindowId, value: false)),
    );
  }

  Future<void> onNewMetaWindow(MetaWindowCreatedEvent event) async {
    final metaWindowId = event.message.id;
    _pendingCreated.add(metaWindowId);
    try {
      await ref.metaWindowNotifier(metaWindowId).create(event.message);
    } finally {
      _pendingCreated.remove(metaWindowId);
    }

    // If the window was removed during the creation await, destroy it now
    // instead of leaking a revived zombie window (its providers were already
    // torn down and must not be re-added).
    final navigationRequested = _navigationRequestedWhilePending.remove(
      metaWindowId,
    );
    if (_removedWhilePending.remove(metaWindowId)) {
      _destroyMetaWindowState(metaWindowId);
      geometryLog.info(
        'window=$metaWindowId creation completed after removal, dropped',
      );
      return;
    }
    if (state.contains(metaWindowId)) {
      return;
    }
    state = state.add(metaWindowId);
    if (navigationRequested) {
      await ref
          .metaWindowNotifier(metaWindowId)
          .patch(
            UpdateNavigationRequested(id: metaWindowId, value: true),
            propagate: false,
          );
    }

    _mappedSubscriptions[metaWindowId] = ref.listenMetaWindow(
      metaWindowId,
      (value) => value.mapped,
      (previouslyMapped, isMapped) {
        if (isMapped && previouslyMapped != isMapped) {
          onMetaWindowMapped(metaWindowId);
        }
      },
    );

    if (event.message.mapped) {
      onMetaWindowMapped(metaWindowId);
    }
  }

  void onMetaWindowMapped(MetaWindowId id, {int retryCount = 0}) {
    // Delays retry (Future.delayed) and interleaved events can land here
    // after the window was destroyed; a read would mount the uninitialized
    // provider.
    if (!state.contains(id)) {
      geometryLog.warning('window=$id mapped event dropped, no longer tracked');
      return;
    }
    final metaWindow = ref.readMetaWindow(id);

    if (ref.read(metaWindowWindowMapProvider).get(id) != null) {
      return;
    }

    _mappedAt[id] = DateTime.now();

    final engine = ref.read(matchingEngineProvider.notifier);

    // A native application's own window (a Web page) is its tile's content,
    // tagged by the compositor as it was created: no matching. A tile gone
    // or closed meanwhile has no use for it: its application closes it.
    if (metaWindow.nativeTile case final tile?) {
      final owner = ApplicationTileId(tile);
      bool isOpen;
      try {
        isOpen = ref.readApplicationTile(owner).native?.isOpen ?? false;
      } on Exception {
        isOpen = false;
      }
      if (isOpen) {
        _recordRouting(metaWindow, branch: 'nativeTile', owner: owner);
        engine.attachMetaWindowTo(owner, id);
      } else {
        nativeApplicationForAppId(metaWindow.appId)?.closeOrphanWindow(owner);
      }
      return;
    }

    // A client-declared parent is authoritative: the window is a dialog of the
    // tile that owns that parent. Walk up dialog chains so a native window is
    // never nested under another dialog.
    if (metaWindow.parent != null) {
      final parentWindowId = ref
          .read(metaWindowWindowMapProvider)
          .get(metaWindow.parent!);
      if (parentWindowId == null) {
        // try again after a short delay because the parent window might
        // not be mapped yet
        if (retryCount < 10) {
          Future.delayed(const Duration(milliseconds: 100), () {
            onMetaWindowMapped(id, retryCount: retryCount + 1);
          });
        }
        return;
      }
      final owner = engine.rootTileFor(parentWindowId);
      _recordRouting(metaWindow, branch: 'clientParent', owner: owner);
      _createDialog(id, owner);
      return;
    }

    // Dialog hints without a client parent: a modal hint is authoritative. A
    // fixed size alone only counts when a real owner relation exists, so a
    // legitimate fixed-size toplevel is never turned into a dialog.
    if (metaWindow.isModal) {
      final owner = engine.resolveDialogOwnerIfAny(id);
      if (owner != null) {
        final rootOwner = engine.rootTileFor(owner);
        _recordRouting(metaWindow, branch: 'modal', owner: rootOwner);
        _createDialog(id, rootOwner);
        return;
      }
    }

    // Steam's "Launching..." dialog belongs to the tile of the game it
    // launches, over its placeholder, rather than to Steam's tile or a tile of
    // its own. The game's window then takes the tile through ordinary
    // matching.
    final steamLaunchingDialogTile = engine.steamLaunchingDialogTileFor(id);
    if (steamLaunchingDialogTile != null) {
      _recordRouting(
        metaWindow,
        branch: 'steamLaunchingDialog',
        owner: steamLaunchingDialogTile,
      );
      _createDialog(id, steamLaunchingDialogTile);
      return;
    }

    // A window opened from an owned window once the launch burst has settled
    // (any owner relation: activation, tracked provenance, process sibling)
    // attaches as a dialog of that owner instead of matching an empty same-app
    // tile. While a burst is still gathering the relation stays an "opened
    // from" hint so the gather/redistribute can run first. The recovery
    // lookups stay silent on this ordinary path.
    final WindowId? relationOwner;
    if (metaWindow.isFixedSized) {
      relationOwner = engine.dialogOwnerFromRelation(id);
    } else if (!engine.isLaunchBurstInProgressFor(id)) {
      relationOwner = engine.dialogOwnerFromRelation(id, log: false);
    } else {
      relationOwner = null;
    }
    if (relationOwner != null) {
      final rootOwner = engine.rootTileFor(relationOwner);
      // A fullscreen-like surface is a top-level application window, not a
      // dialog: a game launched from a launcher or a fullscreen player opened
      // from a browser gets its own tile (or an existing empty placeholder of
      // its app) even though a relation ties it to an owner. The owner tile is
      // excluded so the window cannot simply land back on it.
      if (engine.isFullscreenLike(id)) {
        _recordRouting(metaWindow, branch: 'outputSized', owner: rootOwner);
        unawaited(
          engine.extractMetaWindowToTile(
            id,
            excludedWindowIds: [rootOwner],
            // A game or fullscreen player extracted on its own is shown in
            // gaming mode by default; an existing placeholder keeps its mode.
            newTileDisplayMode: DisplayMode.game,
          ),
        );
        return;
      }
      // A settled relation onto a tile that owns no window is not a dialog:
      // there is no displayed surface for it to belong to, so the window is the
      // application's own window coming back to its now-empty tile. Sweet Home
      // 3D maps a transient "win0" window that the launch burst settles on,
      // closes it, then opens the real window; turning that into a dialog would
      // bury the app's main window in its own tile's dialog area. A fixed-size
      // splash stays a dialog (see `relationAttachesToOwnerAsWindow`).
      if (engine.relationAttachesToOwnerAsWindow(id, rootOwner)) {
        _recordRouting(
          metaWindow,
          branch: 'relationEmptyOwner',
          owner: rootOwner,
        );
        engine.attachMetaWindowTo(rootOwner, id);
        return;
      }
      _recordRouting(metaWindow, branch: 'relation', owner: rootOwner);
      _createDialog(id, rootOwner);
      _reportOpenedWithoutOrigin(metaWindow);
      return;
    }

    _recordRouting(metaWindow, branch: 'ordinary');
    // Read before matching: attaching the window changes the gathering tiles.
    final isLaunching = engine.isLaunchBurstInProgressFor(id);
    engine.addMetaWindow(id);
    if (!isLaunching) {
      _reportOpenedWithoutOrigin(metaWindow);
    }
  }

  void _reportOpenedWithoutOrigin(MetaWindow metaWindow) {
    if (metaWindow.activatedBy != null ||
        metaWindow.isFixedSized ||
        metaWindow.isModal) {
      return;
    }
    _openedWithoutOrigin.add(metaWindow.id);
  }

  /// Records the routing branch chosen for [metaWindow] for the debug recorder.
  void _recordRouting(
    MetaWindow metaWindow, {
    required String branch,
    WindowId? owner,
  }) {
    recordMatchingDecision(
      ref,
      () => MatchingDecision.routing(
        metaWindowId: metaWindow.id,
        appId: metaWindow.appId ?? '',
        pid: metaWindow.pid,
        parent: metaWindow.parent,
        activatedBy: metaWindow.activatedBy,
        isModal: metaWindow.isModal,
        isFixedSized: metaWindow.isFixedSized,
        branch: branch,
        ownerWindowId: owner == null ? null : windowIdKey(owner),
      ),
    );
  }

  void _createDialog(MetaWindowId id, WindowId owner) {
    ref
        .read(windowManagerProvider.notifier)
        .createDialogWindowForMetaWindow(id, owner);
  }

  /// Converts an already-matched window into a dialog when a client-declared
  /// parent, a modal hint or an activation relation arrives after mapping,
  /// while it is still inside its settle window.
  ///
  /// A parent or modal hint is authoritative and reroutes unconditionally. An
  /// activation relation only counts for a regular toplevel once the launch
  /// burst has settled, and only when it resolves to a real owner (it never
  /// falls back to the ordinary best candidate), matching [onMetaWindowMapped].
  void _maybeRerouteAsDialog(MetaWindowId id) {
    // A removal can race past the patch event between dispatches.
    if (!state.contains(id)) {
      geometryLog.warning('window=$id reroute dropped, no longer tracked');
      return;
    }
    final mappedAt = _mappedAt[id];
    if (mappedAt == null ||
        DateTime.now().difference(mappedAt).inMilliseconds >
            MAX_WINDOW_REASSOCIATION_TIME_MS) {
      return;
    }
    final metaWindow = ref.readMetaWindow(id);
    final engine = ref.read(matchingEngineProvider.notifier);

    // A late activation relation must not pull a fullscreen-like surface back
    // into its opener's tile: it is a top-level window. A client parent or
    // modal hint stays authoritative.
    if (!metaWindow.isModal &&
        metaWindow.parent == null &&
        engine.isFullscreenLike(id)) {
      return;
    }

    // Steam's "Launching..." dialog stays on its game's tile: a late
    // activation hint points at Steam's own window.
    if (!metaWindow.isModal &&
        metaWindow.parent == null &&
        engine.steamLaunchingDialogTileFor(id) != null) {
      return;
    }

    final WindowId? owner;
    if (metaWindow.isModal || metaWindow.parent != null) {
      owner = engine.resolveDialogOwnerIfAny(id);
    } else if (metaWindow.activatedBy != null &&
        !engine.isLaunchBurstInProgressFor(id)) {
      owner = engine.dialogOwnerFromRelation(id);
    } else {
      return;
    }
    if (owner == null) {
      return;
    }

    final currentOwner = ref.read(metaWindowWindowMapProvider).get(id);
    if (currentOwner == null) {
      return;
    }
    final rootOwner = engine.rootTileFor(owner);
    if (engine.rootTileFor(currentOwner) == rootOwner) {
      return;
    }
    recordMatchingDecision(
      ref,
      () => MatchingDecision.reroute(
        metaWindowId: id,
        fromWindowId: windowIdKey(currentOwner),
        toWindowId: windowIdKey(rootOwner),
        reason: metaWindow.parent != null
            ? 'parent'
            : metaWindow.isModal
            ? 'modal'
            : 'activation',
      ),
    );
    // The window may already be a dialog of the tile the matcher guessed: an
    // out-of-process dialog (Electron's GTK About box) is created before its
    // xdg-foreign parent relation arrives. Re-parent it instead of leaving it
    // on the wrong tile. `detachForReroute` below only applies to a tile that
    // displays the window directly.
    if (currentOwner is DialogWindowId) {
      ref.dialogWindowNotifier(currentOwner).reparent(rootOwner);
      return;
    }
    // The tile that briefly matched the window only existed to show it: detach
    // the window and dispose the tile when the matcher created it, so the
    // reroute does not leave a stray empty placeholder. The dialog created just
    // after becomes the sole owner.
    (switch (currentOwner) {
              ApplicationTileId() => ref.applicationTileNotifier(currentOwner),
              DialogWindowId() => ref.dialogWindowNotifier(currentOwner),
              EphemeralWindowId() => ref.ephemeralWindowNotifier(currentOwner),
            }
            as WindowProviderMixin)
        .detachForReroute(id);
    _createDialog(id, rootOwner);
  }

  /// Extracts a non-modal, unparented dialog into its own [DisplayMode.game]
  /// tile when it becomes fullscreen-like after mapping (e.g. a game launched
  /// from Heroic or Steam that maps windowed before requesting fullscreen).
  void _maybePromoteFullscreenDialog(MetaWindowId id) {
    if (!state.contains(id) || _extractingToGameTile.contains(id)) {
      return;
    }
    final currentOwner = ref.read(metaWindowWindowMapProvider).get(id);
    if (currentOwner is! DialogWindowId) {
      return;
    }
    final metaWindow = ref.readMetaWindow(id);
    if (metaWindow.isModal || metaWindow.parent != null) {
      return;
    }
    final engine = ref.read(matchingEngineProvider.notifier);
    if (!engine.isFullscreenLike(id)) {
      return;
    }
    _extractingToGameTile.add(id);
    unawaited(
      ref
          .dialogWindowNotifier(currentOwner)
          .extractToTile(newTileDisplayMode: DisplayMode.game)
          .whenComplete(() => _extractingToGameTile.remove(id)),
    );
  }

  void onMetaWindowRemoved(MetaWindowId id) {
    final windowId = ref.read(metaWindowWindowMapProvider).get(id);
    if (windowId != null) {
      (switch (windowId) {
                ApplicationTileId() => ref.applicationTileNotifier(windowId),
                DialogWindowId() => ref.dialogWindowNotifier(windowId),
                EphemeralWindowId() => ref.ephemeralWindowNotifier(windowId),
              }
              as WindowProviderMixin)
          .onMetaWindowRemoved(id);
    }
    _mappedSubscriptions.remove(id)?.close();
    _mappedAt.remove(id);
    _extractingToGameTile.remove(id);
    ref.read(titleReassociationProvider.notifier).forget(id);
    state = state.remove(id);

    // During this removal, MetaWindowState.create may still be awaiting in
    // onNewMetaWindow. Deferring the destroy keeps the removal ordered
    // against the late completion and the state provider never gets
    // re-initialized by a stray interceptor.
    if (_pendingCreated.contains(id)) {
      _removedWhilePending.add(id);
      return;
    }
    _destroyMetaWindowState(id);
  }

  /// Destroys the state provider for [id], tolerating the (never initialized)
  /// error state it throws in when the creation never reached this shell.
  void _destroyMetaWindowState(MetaWindowId id) {
    try {
      ref.metaWindowNotifier(id).destroy();
    } on Object catch (error) {
      geometryLog.warning('destroy of window=$id failed', error);
    }
  }

  void onNewMetaPopup(MetaPopupCreatedEvent event) {
    _popupIds.add(event.message.id);
    ref.metaPopupNotifier(event.message.id).create(event.message);
  }

  void onMetaPopupRemoved(String id) {
    // A removal racing past the creation event would mount the
    // uninitialized provider, which throws by design.
    if (!_popupIds.remove(id)) {
      geometryLog.warning('popup=$id removal dropped, was not tracked');
      return;
    }
    ref.metaPopupNotifier(id).destroy();
  }
}
