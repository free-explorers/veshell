import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/application/model/application_identity.dart';
import 'package:shell/application/model/steam_game.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/dev_tools/provider/matching_logs.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/meta_window/provider/meta_window_window_map.dart';
import 'package:shell/meta_window/provider/process_info_state.dart';
import 'package:shell/monitor/provider/monitor_placement.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/provider/focused_screen.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/matching_decision.dart';
import 'package:shell/window/model/matching_info.serializable.dart';
import 'package:shell/window/model/window_base.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/ephemeral_window_state.dart';
import 'package:shell/window/provider/window_manager/matching_decision_recorder.dart';
import 'package:shell/window/provider/window_manager/matching_utils.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/window/provider/window_manager/windows_available_for_matching.dart';
import 'package:shell/window/provider/window_navigation.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'matching_engine.g.dart';

/// MatchingEngine attributes freshly mapped native windows
/// ([MetaWindowId]) to shell-side [Window] containers
/// ([ApplicationTileId], [DialogWindowId], [EphemeralWindowId]).
///
/// Vocabulary used across this file and the matching utilities:
///
/// - **MetaWindow**: the shell's mirror of one native Wayland/X11 window.
///   Short-lived, mirrors compositor events, reports properties (app id,
///   title, class, pid...) used for matching.
/// - **Window / ApplicationTile**: the shell's own tile abstraction that
///   survives across sessions. It has its own identity (the desktop entry
///   `appId`), an app id that is *preserved* even when the displayed native
///   window reports a different one, and a display mode.
///
/// The engine is deliberately side-channel free: all inputs (users'
/// available windows, properties, provenance) come from providers so the
/// same rules run for the first mapping, for re-dispatch after a change and
/// for the recovery of tracked launches. Observability of the provenance
/// path goes through `matchingLog` ('Matching'), the ordinary matcher is
/// intentionally not logged to keep the baseline signal-free.
@Riverpod(keepAlive: true)
class MatchingEngine extends _$MatchingEngine {
  @override
  IMap<MetaWindowId, WindowId> build() {
    return IMap();
  }

  Window _getWindowState(WindowId windowId) => switch (windowId) {
    EphemeralWindowId() => ref.readEphemeralWindow(windowId),
    ApplicationTileId() => ref.readApplicationTile(windowId),
    DialogWindowId() => ref.readDialogWindow(windowId),
  };

  MatchingInfo _getWindowMatchingInfo(WindowId windowId) => switch (windowId) {
    EphemeralWindowId() =>
      ref.ephemeralWindowNotifier(windowId).getMatchingInfo(),
    ApplicationTileId() =>
      ref.applicationTileNotifier(windowId).getMatchingInfo(),
    DialogWindowId() => throw Exception("Dialog don't have matching infos"),
  };

  /// Whether two app ids name the same application, using the shared identity
  /// rules ([sameApplicationId]): equal ids, or two desktop entries that share
  /// a `StartupWMClass` (a packaging alias such as `org.gnome.SystemMonitor`
  /// vs `gnome-system-monitor-kde`).
  ///
  /// Falls back to exact equality while the desktop entries are still loading,
  /// so a gate never matches more than the raw ids before identities are
  /// available.
  bool _sameApplication(String a, String b) {
    if (a == b) {
      return true;
    }
    final entries = ref.read(localizedDesktopEntriesProvider).value;
    if (entries == null) {
      return false;
    }
    return sameApplicationId(
      a: a,
      b: b,
      entries: entries,
      binaryToAppId: ref.read(binaryToAppIdProvider).value ?? const {},
    );
  }

  /// Picks the application tile that should own a newly mapped native
  /// window.
  ///
  /// The decision is split in three orthogonal steps, in this order:
  ///
  /// 1. **Ordinary matching (baseline).** Candidates are the windows visible
  ///    on an active workspace whose persistent `appId` equals the native
  ///    window's reported app id (exact string match, with the empty string
  ///    matching empty). Among them, `windowMatchingCost` ranks identity
  ///    promises (title, class, startup id, pid, waiting-for-launch).
  ///
  /// 2. **Provenance recovery (tracked launch only).** Consulted only when
  ///    step 1 found *nothing* — never to compete with a baseline result. It
  ///    exists because applications report helper identities that resolve to
  ///    no desktop entry and would therefore create a dead-end new window.
  ///
  /// 3. **Process-sibling recovery.** Also consulted only when step 1 found
  ///    *nothing* and step 2 is unavailable (the application was not launched
  ///    through the tracked launcher). It groups a helper-identified native
  ///    window with a window of the same process (same pid or per-application
  ///    cgroup). See [_sameProcessSiblingFor].
  ///
  /// Worked examples:
  ///
  /// - Steam (tracked) spawns `steamwebhelper` surfaces ("Sign in", main
  ///   window, "Special Offers"). Reported `steamwebhelper` resolves to no
  ///   desktop entry → no ordinary candidate ; provenance points at the
  ///   Steam placeholder since the helper inherits the launch cgroup → the
  ///   Steam placeholder is recovered ✓ (this is the case that motivated
  ///   tracked launches).
  /// - Steam (tracked) launches Godot from within Steam. Its app id does not
  ///   resolve either, so it too recovers into the Steam placeholder, where
  ///   the owner's dispatch then presents it as a *dialog* (extra surface of
  ///   an application that already displays a surface).
  /// - Game with its own desktop file launched by Steam: reported id resolves
  ///   to a *different* entry than `steam` → provenance rejected → new
  ///   application tile, exactly like an untracked launch.
  /// - Code OSS restores two windows at once and only one placeholder
  ///   matches by app id: the tile-side redistributor (not this method) sends
  ///   the overflow to the other placeholder.
  ///
  /// Returns the destination, or `(null, null)` when the caller should
  /// create a new window for the meta window. `excludedWindowIds` removes
  /// candidates (used by the dispatch loop to not send a surface back to the
  /// window it came from, and to avoid double-assigning in one batch).
  (WindowId?, int?) findBestWindowCandidateForMetaWindow(
    MetaWindowId metaWindowId, {
    List<WindowId> excludedWindowIds = const [],
  }) {
    final metaWindow = ref.readMetaWindow(metaWindowId);

    final metaWindowMatchInfo = MatchingInfo.fromMetaWindow(metaWindow);

    final candidateWindowSet = ref
        .read(windowsAvailableForMatchingProvider)
        .where((windowId) {
          if (excludedWindowIds.contains(windowId)) return false;
          final windowState = _getWindowState(windowId);
          return _sameApplication(
            windowState.properties.appId,
            metaWindowMatchInfo.appId,
          );
        });

    if (candidateWindowSet.isEmpty) {
      // Provenance can only recover a match when ordinary matching found no
      // candidate at all. It never competes with the baseline matcher.
      final trackedWindowId = _trackedLaunchOwnerFor(
        metaWindow,
        excludedWindowIds: excludedWindowIds,
      );
      if (trackedWindowId != null) {
        // Cost 0 marks recovered matches as strong, and keeps them winning
        // the dispatch ordering against ordinary candidates of the same
        // batch.
        recordMatchingDecision(
          ref,
          () => MatchingDecision.fallback(
            metaWindowId: metaWindow.id,
            appId: metaWindowMatchInfo.appId,
            pid: metaWindow.pid,
            cgroup: _cgroupFor(metaWindow),
            outcome: 'provenance',
            trackedWindowId: windowIdKey(trackedWindowId),
          ),
        );
        return (trackedWindowId, 0);
      }

      // Same-process recovery: applications report hollow helper identities
      // (`electron`, runtime names) on windows that actually belong to a
      // process whose other window is already owned. This covers sessions
      // where the application was not started by the tracked launcher (or was
      // already running across a shell restart), for which cgroup provenance
      // is unavailable. Consulted only after the tracked-launch owner, so a
      // real launch attribution always wins.
      final siblingWindowId = _sameProcessSiblingFor(
        metaWindow,
        excludedWindowIds: excludedWindowIds,
      );
      if (siblingWindowId != null) {
        recordMatchingDecision(
          ref,
          () => MatchingDecision.fallback(
            metaWindowId: metaWindow.id,
            appId: metaWindowMatchInfo.appId,
            pid: metaWindow.pid,
            cgroup: _cgroupFor(metaWindow),
            outcome: 'processSibling',
            siblingWindowId: windowIdKey(siblingWindowId),
          ),
        );
        return (siblingWindowId, 0);
      }

      matchingLog.info(
        'No candidate for ${metaWindow.id} app_id="${metaWindow.appId}" '
        'pid=${metaWindow.pid} cgroup=${_cgroupFor(metaWindow) ?? 'unknown'} '
        '→ creating a new window '
        '(no app-id candidate, no tracked provenance, no process sibling)',
      );
      recordMatchingDecision(
        ref,
        () => MatchingDecision.fallback(
          metaWindowId: metaWindow.id,
          appId: metaWindowMatchInfo.appId,
          pid: metaWindow.pid,
          cgroup: _cgroupFor(metaWindow),
          outcome: 'newWindow',
        ),
      );
      return (null, null);
    }
    final candidates = candidateWindowSet.toList();
    final costs = _matchingCosts(metaWindowMatchInfo, candidates);
    final bestIndex = _bestMatchingIndex(candidates, costs);

    final bestCost = costs[bestIndex].total;
    recordMatchingDecision(
      ref,
      () => MatchingDecision.candidates(
        metaWindowId: metaWindow.id,
        appId: metaWindowMatchInfo.appId,
        pid: metaWindow.pid,
        excludedWindowIds: [
          for (final windowId in excludedWindowIds) windowIdKey(windowId),
        ],
        candidates: [
          for (var i = 0; i < candidates.length; i++)
            {
              'windowId': windowIdKey(candidates[i]),
              'appId': _getWindowState(candidates[i]).properties.appId,
              'title': _getWindowMatchingInfo(candidates[i]).title,
              'windowClass': _getWindowMatchingInfo(candidates[i]).windowClass,
              'cost': costs[i].toJson(),
            },
        ],
        chosenWindowId: windowIdKey(candidates[bestIndex]),
        chosenCost: bestCost,
        tieBreak: costs.where((c) => c.total == bestCost).length > 1,
      ),
    );

    return (candidates[bestIndex], bestCost);
  }

  /// Deterministic ordering key used only to break exact ties between
  /// candidates. It never overrides a better match.
  String _stableWindowKey(WindowId windowId) => switch (windowId) {
    ApplicationTileId() => 'p:${windowId.uuid}',
    EphemeralWindowId() => 'e:${windowId.uuid}',
    DialogWindowId() => 'd:${windowId.uuid}',
  };

  /// [windowMatchingCost] of each candidate against the same native window, in
  /// order. Shared by every matcher so the cost model has a single call site.
  List<MatchingCost> _matchingCosts(
    MatchingInfo metaWindowMatchInfo,
    List<WindowId> candidates, {
    bool includeWaiting = true,
  }) => [
    for (final windowId in candidates)
      windowMatchingCost(
        metaWindowMatchInfo,
        _getWindowMatchingInfo(windowId),
        _getWindowState(windowId),
        includeWaiting: includeWaiting,
      ),
  ];

  /// Index of the least-cost candidate in [candidates] given [costs].
  ///
  /// The burst mapping order is not stable, so exact ties are broken on the
  /// fixed [_stableWindowKey] instead of relying on iteration order: two
  /// candidates only tie when every signal is identical, and the choice must
  /// still be reproducible. The tie-break never overrides a better match.
  int _bestMatchingIndex(List<WindowId> candidates, List<MatchingCost> costs) {
    var bestIndex = 0;
    for (var i = 1; i < candidates.length; i++) {
      final betterCost = costs[i].total < costs[bestIndex].total;
      final tiedButStable =
          costs[i].total == costs[bestIndex].total &&
          _stableWindowKey(
                candidates[i],
              ).compareTo(_stableWindowKey(candidates[bestIndex])) <
              0;
      if (betterCost || tiedButStable) {
        bestIndex = i;
      }
    }
    return bestIndex;
  }

  /// Best sibling for [metaWindowId] by **ordinary** app-id matching only.
  ///
  /// Deliberately excludes provenance and process-sibling recovery, which are
  /// resolved once at mapping time. Recovery is symmetric (two same-process
  /// windows point at each other), so letting it drive the redistribution move
  /// decisions would make them oscillate; the redistribution compares identity
  /// cost only, and a strictly lower cost wins.
  ///
  /// The gather `waiting` bonus is excluded too ([windowMatchingCost] with
  /// `includeWaiting: false`): it is a dispatch-time signal, and a sibling that
  /// is merely still gathering must not outrank the tile that has just settled
  /// — that would make the window bounce from one settling tile to the next.
  ///
  /// [onlyAmong], when given, restricts the candidates to those tiles.
  (WindowId?, MatchingCost?) findBestOrdinarySiblingFor(
    MetaWindowId metaWindowId, {
    List<WindowId> excludedWindowIds = const [],
    ISet<WindowId>? onlyAmong,
  }) {
    final metaWindow = ref.readMetaWindow(metaWindowId);
    final metaWindowMatchInfo = MatchingInfo.fromMetaWindow(metaWindow);
    final candidates = ref.read(windowsAvailableForMatchingProvider).where((
      windowId,
    ) {
      if (excludedWindowIds.contains(windowId)) return false;
      if (onlyAmong != null && !onlyAmong.contains(windowId)) return false;
      if (windowId is DialogWindowId) return false;
      return _sameApplication(
        _getWindowState(windowId).properties.appId,
        metaWindowMatchInfo.appId,
      );
    }).toList();
    if (candidates.isEmpty) {
      return (null, null);
    }
    final costs = _matchingCosts(
      metaWindowMatchInfo,
      candidates,
      includeWaiting: false,
    );
    final bestIndex = _bestMatchingIndex(candidates, costs);
    return (candidates[bestIndex], costs[bestIndex]);
  }

  /// Re-decides [metaWindowId]'s tile after its generic title became specific.
  ///
  /// Restored sessions map every window with the generic application title
  /// (`Code - OSS`) and only report the workspace title once the renderer has
  /// restored it, seconds later. The launch burst has already spread the
  /// windows by then, so this compares the now-specific title against the
  /// stored identities of the other [burstTiles] — the tiles the same burst
  /// settled across, never unrelated tiles of the application — and moves the
  /// window to a strictly better one. Generic titles never overwrite a tile's
  /// stored matching title, so the discriminator is still there. When the
  /// move leaves the source tile empty, the destination settles at once, so
  /// whatever it was displaying is handed back without the quiet debounce.
  ///
  /// The caller gates this (see `TitleReassociation`): only within
  /// [MAX_TITLE_REASSOCIATION_TIME_MS] of the burst settle, only for a window
  /// whose title was generic at the settle, and never once the user interacted
  /// with the window. The window must still be displayed directly by one of
  /// the burst tiles: a window that became a dialog, or that a later
  /// redistribution moved elsewhere, is left alone.
  ///
  /// Returns whether the window moved.
  bool reassociateMetaWindow(
    MetaWindowId metaWindowId, {
    required ISet<WindowId> burstTiles,
  }) {
    final metaWindow = ref.readMetaWindow(metaWindowId);
    // The raw owner, not its root tile: a dialog's root is its parent tile,
    // which does not own the native window and cannot move it.
    final owner = ref.read(metaWindowWindowMapProvider).get(metaWindowId);
    if (owner == null ||
        owner is DialogWindowId ||
        !burstTiles.contains(owner)) {
      return false;
    }

    final (other, otherCost) = findBestOrdinarySiblingFor(
      metaWindowId,
      excludedWindowIds: [owner],
      onlyAmong: burstTiles,
    );
    if (other == null || otherCost == null) {
      return false;
    }
    final ownerCost = windowMatchingCost(
      MatchingInfo.fromMetaWindow(metaWindow),
      _getWindowMatchingInfo(owner),
      _getWindowState(owner),
      includeWaiting: false,
    );
    if (otherCost.total >= ownerCost.total) {
      return false;
    }

    matchingLog.info(
      'Title re-association: ${metaWindow.id} '
      '(title="${metaWindow.title}") '
      '$owner -> $other owner=$ownerCost sibling=$otherCost',
    );
    switch (owner) {
      case ApplicationTileId():
        ref
            .applicationTileNotifier(owner)
            .moveMetaWindowTo(
              metaWindowId,
              other,
              reason: 'titleReassociation',
              cost: otherCost,
            );
      case EphemeralWindowId():
        ref
            .ephemeralWindowNotifier(owner)
            .moveMetaWindowTo(
              metaWindowId,
              other,
              reason: 'titleReassociation',
              cost: otherCost,
            );
      case DialogWindowId():
        return false;
    }
    // The tile the window left may now be empty. Settle the destination at
    // once so it hands back the window it was displaying in the same frame:
    // leaving that for the quiet debounce would show the emptied tile's
    // placeholder (and hide the window) for half a second, then replay the
    // opening when a window comes back. A source that still owns a window
    // keeps the ordinary debounce.
    if (ownerTileOwnsNoWindow(owner)) {
      switch (other) {
        case ApplicationTileId():
          ref.applicationTileNotifier(other).settleOwnedMetaWindowsNow();
        case EphemeralWindowId():
          ref.ephemeralWindowNotifier(other).settleOwnedMetaWindowsNow();
        case DialogWindowId():
          // A destination is always an ordinary tile.
          break;
      }
    }
    return true;
  }

  /// Matching identity stored for [windowId], for telemetry only.
  MatchingInfo matchingInfoFor(WindowId windowId) =>
      _getWindowMatchingInfo(windowId);

  /// The first same-app tile that owns no native window, in the stable
  /// candidate order. Used to spread leftover windows over empty placeholders
  /// instead of turning them into dialogs.
  WindowId? findEmptySiblingForApp(
    String appId, {
    List<WindowId> excludedWindowIds = const [],
  }) {
    if (appId.isEmpty) {
      return null;
    }
    for (final windowId in ref.read(windowsAvailableForMatchingProvider)) {
      if (excludedWindowIds.contains(windowId)) continue;
      if (windowId is DialogWindowId) continue;
      final state = _getWindowState(windowId);
      if (!_sameApplication(state.properties.appId, appId)) continue;
      if (state.metaWindowId == null) {
        return windowId;
      }
    }
    return null;
  }

  /// Best **empty** persistent placeholder for [metaWindowId] by ordinary
  /// identity cost (title, class, startup id), or `null` when none matches.
  ///
  /// Used by extract-to-tile: a window pulled out of its owner tile lands on an
  /// existing empty placeholder of the same application when one matches,
  /// instead of always spawning a new tile. Occupied tiles are ignored so the
  /// extraction does not simply re-absorb the window into another tile's
  /// displayed set, and [excludedWindowIds] removes the tile it is extracted
  /// from.
  ApplicationTileId? findBestEmptyPlaceholderFor(
    MetaWindowId metaWindowId, {
    List<WindowId> excludedWindowIds = const [],
  }) {
    final metaWindow = ref.readMetaWindow(metaWindowId);
    final metaWindowMatchInfo = MatchingInfo.fromMetaWindow(metaWindow);
    final candidates = ref
        .read(windowsAvailableForMatchingProvider)
        .whereType<ApplicationTileId>()
        .where((windowId) {
          if (excludedWindowIds.contains(windowId)) return false;
          final state = ref.readApplicationTile(windowId);
          if (state.metaWindowId != null) return false;
          return _sameApplication(
            state.properties.appId,
            metaWindowMatchInfo.appId,
          );
        })
        .toList();
    if (candidates.isEmpty) {
      return null;
    }
    final costs = _matchingCosts(metaWindowMatchInfo, candidates);
    return candidates[_bestMatchingIndex(candidates, costs)];
  }

  /// Extracts a native window into a tile.
  ///
  /// Prefers an existing empty placeholder of the same application (see
  /// [findBestEmptyPlaceholderFor]); when none matches, a new application tile
  /// is created with [newTileDisplayMode] (defaulting to the normal mode). An
  /// existing placeholder keeps its own persisted display mode.
  /// [excludedWindowIds] is forwarded so the caller can keep the window from
  /// landing back on the tile it is extracted from. The destination tile is
  /// then brought into view, so an extraction the user triggered (or an
  /// automatic fullscreen-like one) reveals the window it just pulled out.
  Future<WindowId> extractMetaWindowToTile(
    MetaWindowId metaWindowId, {
    List<WindowId> excludedWindowIds = const [],
    DisplayMode? newTileDisplayMode,
  }) async {
    final placeholder = findBestEmptyPlaceholderFor(
      metaWindowId,
      excludedWindowIds: excludedWindowIds,
    );
    final WindowId destination;
    if (placeholder != null) {
      matchingLog.info(
        'Extracting $metaWindowId onto existing empty placeholder $placeholder',
      );
      ref.applicationTileNotifier(placeholder).addMetaWindow(metaWindowId);
      destination = placeholder;
    } else {
      destination = await ref
          .read(windowManagerProvider.notifier)
          .createApplicationTileForMetaWindow(
            metaWindowId: metaWindowId,
            displayMode: newTileDisplayMode,
          );
    }
    // The window now owns its tile: select it, its workspace and its screen and
    // activate the native surface, so the extraction is not silent.
    bringWindowIntoView(ref, destination);
    return destination;
  }

  /// Whether [metaWindowId] is a fullscreen-like surface.
  ///
  /// True when the compositor reports the toplevel fullscreen (`isFullscreen`)
  /// — a protocol-fullscreen window need not have a geometry equal to its
  /// output — or when the window's geometry matches a connected monitor's
  /// logical size (physical mode divided by its fractional scale). Either way
  /// the window is a top-level application surface, not a dialog, even when a
  /// relation ties it to an owner — a game launched from a launcher, a
  /// fullscreen player opened from a browser.
  ///
  /// [MetaWindow.currentOutput] cannot be used here: the compositor only sets
  /// it once the window renders in a tile, i.e. after routing. Every connected
  /// monitor is tried instead.
  bool isFullscreenLike(MetaWindowId metaWindowId) {
    final metaWindow = ref.readMetaWindow(metaWindowId);
    if (metaWindow.isFullscreen) {
      return true;
    }
    return matchesOutputSize(
      metaWindow.geometry?.size,
      ref
          .read(monitorPlacementsProvider)
          .map((placement) => placement.logicalSize),
    );
  }

  /// Resolves the top-level tile that ultimately owns [windowId].
  ///
  /// Dialogs can chain (a dialog opened from a dialog), but a native window
  /// must always attach to the tile at the root of the chain: a dialog is
  /// never nested under another dialog.
  WindowId rootTileFor(WindowId windowId) {
    var current = windowId;
    for (var guard = 0; guard < 32 && current is DialogWindowId; guard++) {
      try {
        current = ref.readDialogWindow(current).parentWindowId;
      } on Object {
        break;
      }
    }
    return current;
  }

  /// The tile that should own a dialog-like window, using the explicit
  /// relations only: client parent, activation "opened from", tracked-launch
  /// provenance, then process sibling. Returns null when nothing authoritative
  /// is known, so a weak hint (a lone fixed size) never turns a regular window
  /// into a dialog. [log] is forwarded to the recovery lookups; it is turned
  /// off on the ordinary matching path so a plain new window does not emit
  /// provenance diagnostics.
  WindowId? dialogOwnerFromRelation(
    MetaWindowId metaWindowId, {
    bool log = true,
  }) {
    final metaWindow = ref.readMetaWindow(metaWindowId);
    final parentId = metaWindow.parent;
    if (parentId != null) {
      final parentTile = ref.read(metaWindowWindowMapProvider).get(parentId);
      if (parentTile != null) {
        return rootTileFor(parentTile);
      }
    }
    final activatedById = metaWindow.activatedBy;
    if (activatedById != null) {
      final activatedByTile = ref
          .read(metaWindowWindowMapProvider)
          .get(activatedById);
      if (activatedByTile != null) {
        return rootTileFor(activatedByTile);
      }
    }
    final tracked = _trackedLaunchOwnerFor(
      metaWindow,
      excludedWindowIds: const [],
      log: log,
    );
    if (tracked != null) {
      return tracked;
    }
    return _sameProcessSiblingFor(
      metaWindow,
      excludedWindowIds: const [],
      log: log,
    );
  }

  /// The tile that should own a dialog-like window, falling back to the
  /// ordinary best candidate when no explicit relation exists.
  WindowId? resolveDialogOwnerIfAny(MetaWindowId metaWindowId) {
    final relation = dialogOwnerFromRelation(metaWindowId);
    if (relation != null) {
      return relation;
    }
    return findBestWindowCandidateForMetaWindow(metaWindowId).$1;
  }

  /// Whether the root tile that ultimately owns [windowId] currently owns no
  /// native window (its displayed-window slot is empty).
  ///
  /// Mirrors the "empty placeholder" notion used by [findEmptySiblingForApp]
  /// and [findBestEmptyPlaceholderFor]: a tile whose displayed window is null.
  bool ownerTileOwnsNoWindow(WindowId windowId) {
    final root = rootTileFor(windowId);
    return switch (root) {
      ApplicationTileId() => ref.readApplicationTile(root).metaWindowId == null,
      EphemeralWindowId() => ref.readEphemeralWindow(root).metaWindowId == null,
      DialogWindowId() => false,
    };
  }

  /// Whether a window carrying an owner relation should attach to its owner
  /// tile as one of its native windows instead of becoming a dialog of it.
  ///
  /// True for a settled, non-fixed-size window whose owner tile owns no native
  /// window: there is no displayed surface for a dialog to belong to, so the
  /// window is the application's own window returning to its now-empty tile.
  /// This covers applications that map a transient first window the launch
  /// burst settles on, close it, then open the real window — Sweet Home 3D's
  /// "win0" — where the real window would otherwise be buried in the empty
  /// tile's dialog area as a dialog of a window that no longer exists.
  ///
  /// A fixed-size window (a splash/updater) is never attached this way: the
  /// dialog area is exactly where such a window belongs while its tile has no
  /// real window yet.
  bool relationAttachesToOwnerAsWindow(
    MetaWindowId metaWindowId,
    WindowId ownerTile,
  ) {
    if (ref.readMetaWindow(metaWindowId).isFixedSized) {
      return false;
    }
    return ownerTileOwnsNoWindow(ownerTile);
  }

  /// Attaches [metaWindowId] to [windowId] as one of its native windows.
  ///
  /// The caller has already chosen the destination (unlike [addMetaWindow],
  /// which runs ordinary matching). A [DialogWindowId] cannot own a displayed
  /// window, so it is ignored.
  void attachMetaWindowTo(WindowId windowId, MetaWindowId metaWindowId) {
    switch (windowId) {
      case ApplicationTileId():
        ref.applicationTileNotifier(windowId).addMetaWindow(metaWindowId);
      case EphemeralWindowId():
        ref.ephemeralWindowNotifier(windowId).addMetaWindow(metaWindowId);
      case DialogWindowId():
        break;
    }
  }

  /// Whether the launch burst that produced [metaWindowId] is still gathering,
  /// so the window must go through ordinary matching instead of attaching as a
  /// dialog of the window it was opened from.
  ///
  /// This is the temporal half of the burst-vs-further-opening distinction.
  /// The primary signal is a tile of the same application currently gathering a
  /// launch (waiting bonus armed): while it is armed the burst must collect and
  /// redistribute, and the clicked tile's waiting bonus already wins the
  /// ordinary match. Relations recorded on the window (`activatedBy`,
  /// provenance, process sibling) are then only owner hints — the lookups are
  /// deliberately silent, unlike [_trackedLaunchOwnerFor] and
  /// [_sameProcessSiblingFor], so the ordinary matching path stays free of
  /// recovery logging.
  bool isLaunchBurstInProgressFor(MetaWindowId metaWindowId) {
    final metaWindow = ref.readMetaWindow(metaWindowId);
    final metaAppId = MatchingInfo.fromMetaWindow(metaWindow).appId;

    // A clicked placeholder may be gathering a launch for an application whose
    // already-running process keeps no provenance (single-instance apps re-home
    // into `app-*.scope`) and opens windows attributed to the first launch's
    // tile. While a placeholder of this app is gathering, route through
    // ordinary matching so the window lands on the clicked tile — its waiting
    // bonus wins — instead of becoming a dialog of the already-assigned one.
    for (final windowId in ref.read(windowManagerProvider).windows) {
      if (windowId is DialogWindowId) continue;
      if (!_isGatheringLaunch(windowId)) continue;
      if (_getWindowState(windowId).properties.appId == metaAppId) {
        return true;
      }
    }

    // The tile that launched the window's process. Covers single-instance
    // relaunches, where the window is created by the already-running instance
    // (keeping the first launch's cgroup) and the activation relation may
    // point at another window.
    final launchingTile = ref
        .read(appLaunchProvider.notifier)
        .windowForPid(metaWindow.pid);
    if (launchingTile != null && _isGatheringLaunch(launchingTile)) {
      return true;
    }

    // The window this one was opened from (activation or client parent).
    for (final ancestor in [metaWindow.activatedBy, metaWindow.parent]) {
      if (ancestor == null) continue;
      final ancestorTile = ref.read(metaWindowWindowMapProvider).get(ancestor);
      if (ancestorTile != null && _isGatheringLaunch(ancestorTile)) {
        return true;
      }
    }

    // Process-sibling fallback for launches without tracked provenance (no
    // systemd user manager): the burst window shares the pid or the
    // per-application cgroup with an already-gathered window.
    final cgroupPath = _cgroupFor(metaWindow);
    for (final entry in ref.read(metaWindowWindowMapProvider).entries) {
      if (entry.key == metaWindow.id) continue;
      final siblingTile = entry.value;
      if (siblingTile is DialogWindowId) continue;
      if (!_isGatheringLaunch(siblingTile)) continue;
      final sibling = ref.readMetaWindow(entry.key);
      final samePid = sibling.pid != 0 && sibling.pid == metaWindow.pid;
      final sameCgroup =
          !samePid &&
          cgroupPath != null &&
          _isPerAppScope(cgroupPath) &&
          cgroupPath == _cgroupFor(sibling);
      if (samePid || sameCgroup) {
        return true;
      }
    }

    return false;
  }

  /// The tiles the matcher may give a window of [appId] to, in the stable
  /// candidate order.
  List<WindowId> tilesOfApplication(String appId) => [
    for (final windowId in ref.read(windowsAvailableForMatchingProvider))
      if (windowId is! DialogWindowId &&
          _sameApplication(_getWindowState(windowId).properties.appId, appId))
        windowId,
  ];

  /// Whether [appId] already shows a window, on any tile.
  ///
  /// Windows rather than processes: an application may stay in the background
  /// without any (Steam, Discord), and then starts as slowly as a first time.
  bool hasOpenWindowOf(String appId) =>
      ref.read(windowManagerProvider).windows.any((windowId) {
        if (windowId is DialogWindowId) return false;
        final window = _getWindowState(windowId);
        return window.metaWindowId != null &&
            _sameApplication(window.properties.appId, appId);
      });

  /// Gathers [metaWindowId] again with the launch burst it belongs to, when
  /// that burst settled a moment ago without it, and returns the burst's tile.
  ///
  /// The settle only waits for a quiet time, and an application may map its
  /// next window later than that (a browser restoring its session on a cold
  /// start). Nothing tells such a window from one the user just opened, but
  /// gathering either is harmless: the redistribution gives it the tile it
  /// matches strictly better or an empty one of its application, and makes it
  /// a dialog of the burst's tile otherwise.
  ///
  /// Returns null, and leaves the window to the ordinary routing, when:
  /// - it is a dialog by its own hints (a parent, modal, a fixed size) or a
  ///   fullscreen-like surface, which gets a tile of its own;
  /// - no burst of its application settled within [MAX_LATE_WINDOW_TIME_MS],
  ///   or its process is not the one of that launch;
  /// - the application has no other tile it could go to.
  WindowId? reopenLaunchBurstFor(MetaWindowId metaWindowId) {
    final metaWindow = ref.readMetaWindow(metaWindowId);
    if (metaWindow.parent != null ||
        metaWindow.isModal ||
        metaWindow.isFixedSized ||
        isFullscreenLike(metaWindowId)) {
      return null;
    }
    final appId = MatchingInfo.fromMetaWindow(metaWindow).appId;
    final tiles = tilesOfApplication(appId);
    if (tiles.length < 2) {
      return null;
    }
    final launchingTile = ref
        .read(appLaunchProvider.notifier)
        .windowForPid(metaWindow.pid);
    final now = DateTime.now();
    WindowId? origin;
    DateTime? latest;
    for (final windowId in tiles) {
      final burst = switch (windowId) {
        ApplicationTileId() =>
          ref.applicationTileNotifier(windowId).settledBurst,
        EphemeralWindowId() =>
          ref.ephemeralWindowNotifier(windowId).settledBurst,
        DialogWindowId() => null,
      };
      if (burst == null ||
          now.difference(burst.settledAt).inMilliseconds >
              MAX_LATE_WINDOW_TIME_MS ||
          !(launchingTile == windowId ||
              (metaWindow.pid != 0 && burst.pids.contains(metaWindow.pid)))) {
        continue;
      }
      if (latest == null || burst.settledAt.isAfter(latest)) {
        origin = windowId;
        latest = burst.settledAt;
      }
    }
    switch (origin) {
      case ApplicationTileId():
        ref.applicationTileNotifier(origin).gatherLateWindow(metaWindowId);
      case EphemeralWindowId():
        ref.ephemeralWindowNotifier(origin).gatherLateWindow(metaWindowId);
      case DialogWindowId() || null:
        return null;
    }
    return origin;
  }

  /// Tells the tile whose launch [metaWindowId] came with, if it is a recent
  /// one, that the window changed title.
  void noteLaunchTitle(MetaWindowId metaWindowId, String appId) {
    for (final windowId in tilesOfApplication(appId)) {
      switch (windowId) {
        case ApplicationTileId():
          ref.applicationTileNotifier(windowId).noteLaunchTitle(metaWindowId);
        case EphemeralWindowId():
          ref.ephemeralWindowNotifier(windowId).noteLaunchTitle(metaWindowId);
        case DialogWindowId():
          break;
      }
    }
  }

  /// Gives [windowId] back the [identity] it had before a launch burst, for the
  /// burst's windows to be compared with it again. A tile gathering a launch of
  /// its own keeps what it has.
  void restoreMatchingIdentity(WindowId windowId, MatchingInfo identity) {
    if (_isGatheringLaunch(windowId)) return;
    switch (windowId) {
      case ApplicationTileId():
        ref.applicationTileNotifier(windowId).restoreMatchingIdentity(identity);
      case EphemeralWindowId():
        ref.ephemeralWindowNotifier(windowId).restoreMatchingIdentity(identity);
      case DialogWindowId():
        break;
    }
  }

  /// Makes [windowId] take the identity of the window it displays again, after
  /// [restoreMatchingIdentity].
  void adoptDisplayedIdentity(WindowId windowId) {
    switch (windowId) {
      case ApplicationTileId():
        ref.applicationTileNotifier(windowId).adoptDisplayedIdentity();
      case EphemeralWindowId():
        ref.ephemeralWindowNotifier(windowId).adoptDisplayedIdentity();
      case DialogWindowId():
        break;
    }
  }

  /// The tile whose launch Steam is carrying out when [metaWindowId] is
  /// Steam's "Launching..." dialog, or null.
  ///
  /// Resuming a Steam game asks Steam to start it, and Steam shows a
  /// "Launching..." dialog (titled in the user's language) until the game's
  /// window maps. That dialog is a Steam client window (class `steam`, drawn
  /// by `steamwebhelper` in Steam's own cgroup): no relation ties it to the
  /// game's tile, and its class vetoes the tile's `steam_app_<id>`, so it used
  /// to open a tile of its own. It belongs to the game's tile, shown over its
  /// placeholder until the game's window takes the tile.
  ///
  /// Steam gives the dialog no hint of the game: its `STEAM_GAME` property is
  /// the client's own 769, its type `NORMAL`, and it shares the group leader
  /// of every Steam window. What sets it apart is its size, fixed at 600×286
  /// ([isSteamLaunchingDialog]). It counts only while a tile still waits for
  /// the first window of a launch Steam carries out
  /// ([ApplicationTileState.awaitedLaunchCarrier]); of several such tiles,
  /// the latest launch wins.
  ApplicationTileId? steamLaunchingDialogTileFor(MetaWindowId metaWindowId) {
    final metaWindow = ref.readMetaWindow(metaWindowId);
    if (!isSteamLaunchingDialog(
      appId: metaWindow.appId,
      windowClass: metaWindow.windowClass,
      isFixedSized: metaWindow.isFixedSized,
      size: metaWindow.geometry?.size,
    )) {
      return null;
    }
    ApplicationTileId? latest;
    DateTime? latestSince;
    for (final windowId in ref.read(windowManagerProvider).windows) {
      if (windowId is! ApplicationTileId) continue;
      if (!isCarriedOutBySteam(
        ref.applicationTileNotifier(windowId).awaitedLaunchCarrier,
      )) {
        continue;
      }
      final since = _getWindowMatchingInfo(windowId).waitingForAppSince;
      if (latest == null ||
          (since != null &&
              (latestSince == null || since.isAfter(latestSince)))) {
        latest = windowId;
        latestSince = since;
      }
    }
    return latest;
  }

  /// Whether [windowId] is a tile currently gathering a launch burst.
  bool _isGatheringLaunch(WindowId windowId) => switch (windowId) {
    EphemeralWindowId() =>
      ref.ephemeralWindowNotifier(windowId).isGatheringLaunch,
    ApplicationTileId() =>
      ref.applicationTileNotifier(windowId).isGatheringLaunch,
    DialogWindowId() => false,
  };

  /// Returns the application tile owning the tracked launch of the given
  /// native window, if provenance is known and the window is still an eligible
  /// destination.
  ///
  /// How provenance is established: every application launch runs inside a
  /// disposable, uniquely named `veshell-launch-*.service` cgroup whose key
  /// (native window id → placeholder) is kept in [AppLaunch] until the tracked
  /// service exits. A native window belongs to a launch when its process is
  /// still in that cgroup. Descendants keep their parent cgroup, which is
  /// what makes helpers ("steamwebhelper", Electron runtimes, games launched
  /// from Steam) inherit attribution even though they report their own app id.
  ///
  /// A recovered match must not override a clearly identified different
  /// application: if the native window reports an app id that resolves to a
  /// desktop entry unrelated to the launching placeholder (e.g. a game with
  /// its own `game.desktop` launched by Steam), provenance is not trusted and
  /// the caller falls back to its ordinary behavior. See
  /// [_isUnrelatedApplication] for the identity resolution rules.
  ///
  /// Failure reasons are logged under 'Matching' with the resolved cgroup
  /// path, which also makes cgroup-migration issues visible (applications
  /// re-homing into `app-*.scope` are inherently not attributable).
  WindowId? _trackedLaunchOwnerFor(
    MetaWindow metaWindow, {
    required List<WindowId> excludedWindowIds,
    bool log = true,
  }) {
    final appLaunch = ref.read(appLaunchProvider.notifier);
    final cgroupPath = _cgroupFor(metaWindow);
    final trackedWindowId = appLaunch.windowForPid(metaWindow.pid);
    if (trackedWindowId == null) {
      if (log) {
        matchingLog.info(
          'Provenance unavailable for ${metaWindow.id} '
          'pid=${metaWindow.pid} app_id="${metaWindow.appId}" '
          'cgroup=${cgroupPath ?? 'unknown'}',
        );
      }
      return null;
    }
    if (excludedWindowIds.contains(trackedWindowId)) {
      if (log) {
        matchingLog.info(
          'Provenance owner $trackedWindowId excluded for ${metaWindow.id} '
          'pid=${metaWindow.pid} app_id="${metaWindow.appId}"',
        );
      }
      return null;
    }
    if (!ref
        .read(windowsAvailableForMatchingProvider)
        .contains(trackedWindowId)) {
      if (log) {
        matchingLog.info(
          'Provenance owner $trackedWindowId not available for matching '
          '(meta window ${metaWindow.id} app_id="${metaWindow.appId}")',
        );
      }
      return null;
    }

    if (_isUnrelatedApplication(metaWindow, trackedWindowId)) {
      if (log) {
        matchingLog.info(
          'Provenance rejected: ${metaWindow.id} app_id="${metaWindow.appId}" '
          'identified as unrelated to launch $trackedWindowId',
        );
      }
      return null;
    }

    if (log) {
      matchingLog.info(
        'Provenance recovered ${metaWindow.id} '
        'pid=${metaWindow.pid} app_id="${metaWindow.appId}" '
        '→ $trackedWindowId',
      );
    }
    return trackedWindowId;
  }

  /// Returns the shell window already owning a native window from the *same
  /// process* (same pid, or same per-application cgroup when pids differ), if
  /// any.
  ///
  /// Motivation: some applications advertise a hollow helper identity
  /// (`electron`, runtime names) on windows that actually belong to an
  /// application whose other window is already owned — e.g. Code OSS opening
  /// its About window with `app_id="electron"` while the main window reports
  /// `code-oss`. When the application was not launched through the tracked
  /// launcher (already running across a shell restart, or started by another
  /// session), [AppLaunch] has no attribution and the window would otherwise
  /// become a standalone tile.
  ///
  /// Only consulted when ordinary app-id matching found nothing and the
  /// tracked-launch owner is unavailable, so it never overrides a real
  /// identity match. The recovered destination is returned as a strong
  /// (cost 0) match, letting the owner's dispatch group the extra window as a
  /// dialog under its already-displayed sibling — exactly like a helper
  /// window recovered through cgroup provenance.
  ///
  /// Two gates keep the fallback conservative:
  ///
  /// 1. The candidate must share the pid, or a *per-application* cgroup
  ///    (`app-*.scope`). Shared session/wrapper cgroups are ignored because
  ///    they host unrelated applications.
  /// 2. The identity must not resolve to a different desktop entry than the
  ///    sibling tile ([_isUnrelatedApplication]), matching tracked
  ///    provenance.
  ///
  /// Window shape ([MetaWindow.isFixedSized], [MetaWindow.isModal]) is *not*
  /// required: when no application tile can host the window, grouping it
  /// under its process sibling is preferred over a standalone tile.
  WindowId? _sameProcessSiblingFor(
    MetaWindow metaWindow, {
    required List<WindowId> excludedWindowIds,
    bool log = true,
  }) {
    if (metaWindow.pid == 0) {
      return null;
    }

    final windowMap = ref.read(metaWindowWindowMapProvider);
    if (windowMap.isEmpty) {
      return null;
    }

    final availableForMatching = ref.read(windowsAvailableForMatchingProvider);
    final cgroupPath = _cgroupFor(metaWindow);
    // Several tiles can hold windows of the same process (every Code OSS
    // window belongs to one Electron process). The window was most likely
    // opened from the tile the user is on, so that one wins; otherwise the
    // first sibling found does.
    final focusedTile = _focusedTile();
    WindowId? firstSiblingWindowId;

    for (final entry in windowMap.entries) {
      final siblingMetaWindowId = entry.key;
      final siblingWindowId = entry.value;
      if (siblingMetaWindowId == metaWindow.id) continue;
      if (excludedWindowIds.contains(siblingWindowId)) continue;
      if (!availableForMatching.contains(siblingWindowId)) continue;

      final siblingMetaWindow = ref.readMetaWindow(siblingMetaWindowId);
      final samePid =
          siblingMetaWindow.pid != 0 && siblingMetaWindow.pid == metaWindow.pid;
      // A shared cgroup is a weak signal: wrapper scopes (terminals, launcher
      // scripts, `systemd-run` wrappers) host unrelated applications. Only
      // trust it for per-application scopes (`app-*.scope`), which systemd
      // creates one of per launched application.
      final sameCgroup =
          !samePid &&
          cgroupPath != null &&
          _isPerAppScope(cgroupPath) &&
          cgroupPath == _cgroupFor(siblingMetaWindow);

      if (!samePid && !sameCgroup) {
        continue;
      }

      // A shared process/cgroup is not enough: a helper process can also open
      // a window that genuinely belongs to another application. Reject the
      // recovery when the reported identity resolves to a different desktop
      // entry than the sibling tile, mirroring tracked-launch provenance.
      if (_isUnrelatedApplication(metaWindow, siblingWindowId)) {
        if (log) {
          matchingLog.info(
            'Process-sibling rejected: ${metaWindow.id} '
            'app_id="${metaWindow.appId}" identified as unrelated to '
            '$siblingWindowId',
          );
        }
        continue;
      }

      final isFocused = siblingWindowId == focusedTile;
      if (!isFocused && firstSiblingWindowId != null) continue;
      if (log) {
        matchingLog.info(
          'Process-sibling recovered ${metaWindow.id} '
          'pid=${metaWindow.pid} app_id="${metaWindow.appId}" '
          '(cgroup=${cgroupPath ?? 'unknown'}) '
          '→ $siblingWindowId '
          '(same ${samePid ? 'pid' : 'cgroup'} as $siblingMetaWindowId'
          '${isFocused ? ', focused tile' : ''})',
        );
      }
      if (isFocused) return siblingWindowId;
      firstSiblingWindowId = siblingWindowId;
    }
    return firstSiblingWindowId;
  }

  /// The tile selected in the selected workspace of the focused screen, if
  /// any: the window the user is working in.
  WindowId? _focusedTile() {
    final screenId = ref.read(focusedScreenProvider);
    if (screenId == null) return null;
    final screen = ref.readScreen(screenId);
    final workspaceIndex = screen.selectedIndex;
    if (workspaceIndex < 0 || workspaceIndex >= screen.workspaceList.length) {
      return null;
    }
    final workspace = ref.readWorkspace(screen.workspaceList[workspaceIndex]);
    final tileIndex = workspace.selectedIndex;
    // The slot past the last tile is the application launcher.
    if (tileIndex < 0 || tileIndex >= workspace.applicationTiles.length) {
      return null;
    }
    return workspace.applicationTiles[tileIndex];
  }

  /// Whether a unified cgroup path names a per-application systemd scope
  /// (`app-<name>-<pid>.scope`), as opposed to a session/terminal/wrapper
  /// scope that may host several unrelated applications.
  bool _isPerAppScope(String cgroupPath) {
    final basename = cgroupPath.split('/').last;
    return basename.startsWith('app-') && basename.endsWith('.scope');
  }

  /// Unified cgroup path of the process behind a native window, or null when
  /// unknown. Comes from the compositor-provided process facts (refreshed at
  /// creation, on pid change and on map), which keeps the value reachable
  /// after the process exits — unlike a `/proc` read at match time. Exposed as
  /// a single call site so diagnostics and sibling recovery share it.
  String? _cgroupFor(MetaWindow metaWindow) {
    final processInfo = ref.read(processInfoStateProvider.notifier);
    return processInfo.forPid(metaWindow.pid)?.cgroup;
  }

  /// When provenance disagrees with the native window's *own* identity.
  ///
  /// \> Reported app ids are noisy: binaries and runtimes surface names like
  /// \> `steamwebhelper`, `electron` or `Godot_Engine` for windows that actually
  /// \> belong to another application. To avoid those hollow ids defeating the
  /// \> recovery (and, on the other side, avoid forcing an unrelated app into
  /// \> a placeholder), the decision is taken on **desktop-entry identity**
  /// \> ([applicationsDiffer]):
  ///
  /// 1. Resolve both the reported id and the launching placeholder's app id to
  ///    desktop entries ([resolveLocalizedDesktopEntry]: exact id, then binary
  ///    name via `binaryToAppId`, then a case-insensitive `StartupWMClass`
  ///    scan).
  /// 2. Two entries are the same application when they share the entry id or a
  ///    non-empty `StartupWMClass`. The executable is deliberately not used:
  ///    `Exec`/`TryExec` basenames are shared by unrelated entries
  ///    (`gnome-control-center` × 28, `flatpak` × 11), so matching on them
  ///    would merge those applications.
  /// 3. Conflict (return true) only when *both* resolve to entries that are
  ///    different applications.
  /// 4. Anything else (empty id, unresolved id or entry on either side) is
  ///    treated as a helper/wrapper identity: provenance wins.
  ///
  /// Examples:
  ///
  /// - reported `steamwebhelper`, launch `steam` — unresolved → compatible,
  ///   recovery allowed.
  /// - reported `brave`, launch `brave-browser` — both resolve, same entry →
  ///   related, recovery allowed.
  /// - reported `org.gnome.SystemMonitor`, launch `gnome-system-monitor-kde` —
  ///   different entries but the same `StartupWMClass=gnome-system-monitor` →
  ///   related, recovery allowed (the packaging-alias case).
  /// - reported `game-xyz`, launch `steam`, both resolvable and different →
  ///   conflict, provenance rejected (caller creates a fresh window).
  ///
  /// Note the asymmetry: an unresolvable id like `Godot_Engine` launched by
  /// Steam also recovers into the Steam placeholder (then shows as dialog).
  /// That is accepted: without a desktop file there is nothing else to
  /// attribute the window to.
  bool _isUnrelatedApplication(
    MetaWindow metaWindow,
    WindowId trackedWindowId,
  ) {
    final reportedAppId = metaWindow.appId ?? '';
    if (reportedAppId.isEmpty) {
      return false;
    }

    final entries = ref.read(localizedDesktopEntriesProvider).value;
    if (entries == null) {
      // Desktop entries are not loaded yet: identity cannot be compared.
      return false;
    }
    final binaryToAppId = ref.read(binaryToAppIdProvider).value ?? const {};

    final launchAppId = _getWindowState(trackedWindowId).properties.appId;

    if (!applicationsDiffer(
      reportedAppId: reportedAppId,
      launchAppId: launchAppId,
      entries: entries,
      binaryToAppId: binaryToAppId,
    )) {
      return false;
    }

    matchingLog.info(
      'Identity conflict for window ${metaWindow.id}: '
      'reported app_id="$reportedAppId" '
      'but launch app_id="$launchAppId"',
    );
    return true;
  }

  void matchMetaWindowToBestWindowCandidate(MetaWindowId metaWindowId) {
    final (leastCostCandidate, _) = findBestWindowCandidateForMetaWindow(
      metaWindowId,
    );

    switch (leastCostCandidate) {
      case ApplicationTileId():
        ref
            .applicationTileNotifier(leastCostCandidate)
            .addMetaWindow(metaWindowId);
      case EphemeralWindowId():
        ref
            .ephemeralWindowNotifier(leastCostCandidate)
            .addMetaWindow(metaWindowId);
      case _:
        // A fullscreen-like window with no tile of its own (a game launched
        // by Steam, which gives it no opener relation) gets a tile in gaming
        // mode, like the relation branch's automatic extraction does.
        final fullscreenLike = isFullscreenLike(metaWindowId);
        // While the focused screen's overview is open, the user is working
        // there: the window opens in it, as an ephemeral window, instead of
        // as a new tile in the workspace behind it.
        final screenId = ref.read(focusedScreenProvider);
        if (!fullscreenLike &&
            screenId != null &&
            ref.read(overviewStateProvider(screenId)).isDisplayed) {
          matchingLog.info(
            'No tile for $metaWindowId: opening it in the open overview',
          );
          unawaited(
            ref
                .read(overviewStateProvider(screenId).notifier)
                .adoptMetaWindow(metaWindowId),
          );
          return;
        }
        unawaited(
          ref
              .read(windowManagerProvider.notifier)
              .createApplicationTileForMetaWindow(
                metaWindowId: metaWindowId,
                displayMode: fullscreenLike ? DisplayMode.game : null,
              ),
        );
    }
  }

  /// Add a new Surface to the matching engine.
  void addMetaWindow(MetaWindowId metaWindowId) {
    ref
        .read(matchingLogsProvider.notifier)
        .print('Add MetaWindow $metaWindowId to matching engine');
    matchMetaWindowToBestWindowCandidate(metaWindowId);
  }
}
