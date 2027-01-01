import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart';
import 'package:shell/application/model/launch_config.serializable.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/meta_window/provider/meta_window_window_map.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/launch_burst_timing.serializable.dart';
import 'package:shell/window/model/matching_decision.dart';
import 'package:shell/window/model/matching_info.serializable.dart';
import 'package:shell/window/model/window_base.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/ephemeral_window_state.dart';
import 'package:shell/window/provider/process_command_owners.dart';
import 'package:shell/window/provider/window_manager/launch_burst_timing_state.dart';
import 'package:shell/window/provider/window_manager/launch_events.dart';
import 'package:shell/window/provider/window_manager/matching_decision_recorder.dart';
import 'package:shell/window/provider/window_manager/matching_engine.dart';
import 'package:shell/window/provider/window_manager/matching_utils.dart';
import 'package:shell/window/provider/window_manager/title_reassociation.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';

/// Shared behavior of the shell's window containers (persistent, dialog,
/// ephemeral) for owning native windows.
///
/// - **Owning:** [addMetaWindow] maps a [MetaWindowId] to this shell window
///   (`metaWindowWindowMapProvider`) and subscribes to its property changes;
///   the shell then renders whatever native window this tile decides to
///   display inside the tile.
/// - **Matching identity:** [MatchingInfo] — app id, title, class, startup
///   id, pid — is snapshotted once in [initialize] from the window
///   properties, the same values the matching engine scores. It is the
///   matching fingerprint that is *not* polluted by whatever the displayed
///   native window reports afterwards (that data flows to the persisted
///   `properties` instead — see `onMetaWindowDisplayedPropertiesChanged`
///   implementations).
/// - **Waiting:** [waitForSurface] arms the "newly launched" gather bonus
///   (see `windowMatchingCost`); it stays armed for the whole burst and is
///   cleared at the burst settle.
/// - **Redistribution:** when a shell window owns several native windows, the
///   cheapest-to-match one is displayed and the rest are redistributed
///   ([_redistributeOwnedMetaWindows]) after a short settling delay, so bursts
///   of same-app windows don't re-route through half-open state.
/// Maximum automatic reopen attempts for a launched tile whose gathered
/// windows all ended up better matched by siblings. Bounded so a misbehaving
/// application cannot loop.
const _maxLaunchReopenAttempts = 1;

/// Added to the display cost of a fixed-size native window so a tile prefers
/// the application's real (resizable) window over a transient fixed-size
/// helper (e.g. Discord's "Discord Updater" while the real "Discord" window is
/// present). Larger than a title mismatch (50) so it overrides a stale stored
/// title that exactly matches the helper, smaller than `INF_COST`.
const _fixedSizeDisplayPenalty = 100;

/// A launch burst that settled, kept for the windows that may still come (see
/// `MatchingEngine.reopenLaunchBurstFor`).
class SettledLaunchBurst {
  const SettledLaunchBurst({
    required this.settledAt,
    required this.identities,
    required this.pids,
    required this.windows,
  });

  final DateTime settledAt;

  /// What each tile of the application stood for before the burst's windows
  /// were given to them. A tile takes the identity of the window it receives:
  /// the better match that comes late is compared with these.
  final Map<WindowId, MatchingInfo> identities;

  /// The processes of the burst's windows.
  final Set<int> pids;

  /// Every window the burst gathered, on whichever tile it is now.
  final Set<MetaWindowId> windows;
}

mixin WindowProviderMixin<T extends Window> {
  T get state;
  set state(T value);
  Ref get ref;
  KeepAliveLink? _keepAliveLink;

  final Map<MetaWindowId, ProviderSubscription<MetaWindow>>
  _metaWindowSubscriptions = {};

  MetaWindowId? _displayedMetaWindowId;

  /// Whether the matcher created this tile for a single native window rather
  /// than the user (see [markAutoCreatedForMatching]). Runtime-only.
  bool _autoCreatedForMatching = false;

  late MatchingInfo _matchingInfo;

  Timer? _debouncedTimer;

  /// Whether this tile is the origin of an in-flight launch burst: it gathers
  /// the whole burst (waiting bonus armed), then at the settle it dispatches
  /// the windows a sibling matches better and keeps the rest. Cleared at the
  /// burst settle. See [_finalizeLaunchBurst].
  bool _launchOrigin = false;

  /// Whether the origin owned a native window at some point during this
  /// launch. Reopening only happens when a window arrived and then left, never
  /// when the launch produced no window at all.
  bool _everOwnedWindow = false;

  /// Whether the origin owned a *resizable* native window at some point during
  /// this launch. Reopening is gated on this, not on [_everOwnedWindow]: a
  /// burst that only ever produced a fixed-size helper/splash (Discord's
  /// updater) or a genuinely fixed-size final surface must not relaunch the
  /// application when that window closes.
  bool _everOwnedResizableWindow = false;
  int _reopenAttempts = 0;

  /// When the in-flight launch gather started, used to bound the fixed-size
  /// deferral in [_shouldDeferSettleForFixedSize].
  DateTime? _launchGatherStartedAt;

  /// The quiet time that settles this tile's launch burst, learned from the
  /// application's previous launches (see [LaunchBurstTiming]).
  ///
  /// Every window and title change re-arms the timer. It should cover an
  /// application that maps its startup windows apart (a browser restoring its
  /// session): a later window reopens the burst, which shows as windows
  /// changing tile.
  Duration _settleWait = minLaunchSettleWait;

  /// Whether the application already showed a window when it was launched.
  bool _wasAlreadyRunning = false;

  /// When the launch's latest window came, which bounds how long titles keep
  /// its burst open.
  DateTime? _lastLaunchWindowAt;

  /// Ends the measure of the launch's gaps ([LaunchEvents]).
  Timer? _recordGapTimer;

  SettledLaunchBurst? _settledBurst;

  /// The launch burst this tile was the origin of, once it settled.
  SettledLaunchBurst? get settledBurst => _launchOrigin ? null : _settledBurst;

  /// Whether the origin lost all its windows and waits for a late one before
  /// it launches the application again.
  bool _isAwaitingLateWindow = false;

  /// Initialized a Window by keeping it alive and setting the surface.
  void initialize(T window) {
    _keepAliveLink?.close();
    _keepAliveLink = ref.keepAlive();
    state = window;
    _matchingInfo = MatchingInfo.fromWindowProperties(window.properties);
    if (state.metaWindowId != null) {
      addMetaWindow(state.metaWindowId!);
    }
  }

  /// Assign a native window to this tile and subscribe to its changes.
  ///
  /// While this tile is a launch origin the waiting bonus stays armed, so the
  /// whole burst keeps gathering here; it is cleared at the burst settle, after
  /// which ownership follows the title (see [_finalizeLaunchBurst]).
  void addMetaWindow(MetaWindowId metaWindowId) {
    // A native window was attributed to this tile: its launch is no longer a
    // pending startup that closing the tile may cancel.
    ref.read(appLaunchProvider.notifier).markProducedWindow(state.windowId);
    ref
        .read(processCommandOwnersProvider.notifier)
        .claim(
          ref.read(metaWindowStateProvider(metaWindowId)).pid,
          state.windowId,
          metaWindowId,
        );
    if (_launchOrigin) {
      _everOwnedWindow = true;
      _isAwaitingLateWindow = false;
      _lastLaunchWindowAt = DateTime.now();
      // The measure goes on until the burst settles with this window.
      _recordGapTimer?.cancel();
      if (!ref.read(metaWindowStateProvider(metaWindowId)).isFixedSized) {
        _everOwnedResizableWindow = true;
        // A splash is left out: the gather waits for the window after it.
        ref
            .read(launchEventsProvider)
            .recordWindow(
              state.windowId,
              metaWindowId,
              ref.read(metaWindowStateProvider(metaWindowId)).title,
              isLate: _settledBurst != null,
            );
      }
    } else {
      _matchingInfo = _matchingInfo.copyWith(waitingForAppSince: null);
    }
    ref
        .read(metaWindowWindowMapProvider.notifier)
        .set(metaWindowId, state.windowId);
    _listenForMetaWindowChanges(metaWindowId);
    _onMetaWindowsChanges();
  }

  /// Recomputes which owned native window should be displayed.
  ///
  /// With a single owned window the choice is trivial. With several, the
  /// cheapest-to-match one wins: identity promises recorded at launch time
  /// (desktop-entry name, class) decide which native window best fits the
  /// tile.
  ///
  /// A settling timer defers the *dispatch decision*: a burst arrives
  /// as a series of events and dispatching on every event would bounce windows
  /// between placeholders before titles have settled. A launch origin always
  /// arms it (to finalize the gather), a non-origin tile only when it has an
  /// overflow to dispatch.
  void _onMetaWindowsChanges() {
    _debouncedTimer?.cancel();
    _recomputeDisplayedMetaWindow();

    if (_launchOrigin || _metaWindowSubscriptions.length > 1) {
      _debouncedTimer = Timer(
        _launchOrigin
            ? _nextSettleWait()
            : const Duration(milliseconds: OVERFLOW_SETTLE_TIME_MS),
        _onSettleTimer,
      );
    }
  }

  /// How long the burst must stay quiet from now on to settle.
  ///
  /// Each change starts the wait again, but never past [maxLaunchSettleWait]
  /// after the latest window: a title that keeps changing (a clock, a
  /// progress) would otherwise hide the other windows for as long.
  Duration _nextSettleWait() {
    final windowAt = _lastLaunchWindowAt;
    if (windowAt == null || _metaWindowSubscriptions.isEmpty) {
      return _settleWait;
    }
    final left = maxLaunchSettleWait - DateTime.now().difference(windowAt);
    if (left.isNegative) return Duration.zero;
    return left < _settleWait ? left : _settleWait;
  }

  /// Settles this tile's owned windows without waiting for them to be quiet.
  ///
  /// Used on the destination of a late title re-association that emptied the
  /// tile the window came from: waiting for the quiet timer would leave that
  /// tile on its placeholder (and hide the window this tile was still
  /// displaying) for the whole delay. Redistributing at once hands that window
  /// back in the same frame, so the emptied tile swaps its displayed window in
  /// place instead of playing the placeholder closing and the opening of the
  /// window that comes back.
  void settleOwnedMetaWindowsNow() {
    // A launch origin is still gathering: its timer must finalize the burst,
    // not dispatch an overflow early.
    if (_launchOrigin || _metaWindowSubscriptions.length < 2) {
      return;
    }
    _debouncedTimer?.cancel();
    _debouncedTimer = null;
    _redistributeOwnedMetaWindows();
  }

  /// Fires once the owned windows have been quiet. A launch origin finalizes its
  /// gather, unless the only windows it has produced so far are fixed-size and
  /// the splash deferral budget is not exhausted yet, in which case the timer
  /// is re-armed. A non-origin tile with an overflow redistributes.
  void _onSettleTimer() {
    if (_launchOrigin) {
      if (_shouldDeferSettleForFixedSize()) {
        _debouncedTimer = Timer(_settleWait, _onSettleTimer);
        return;
      }
      _finalizeLaunchBurst();
    } else if (_metaWindowSubscriptions.length > 1) {
      _redistributeOwnedMetaWindows();
    }
  }

  /// Whether the launch gather must stay open because the only windows it has
  /// produced so far are fixed-size (a splash or updater).
  ///
  /// Such applications map a transient fixed-size helper first and the real
  /// window hundreds of milliseconds later. Settling on the helper alone would
  /// make the real window look like a *further opening* and turn it into a
  /// dialog instead of the tile's displayed window. The deferral is bounded by
  /// [MAX_SPLASH_GATHER_TIME_MS] so a genuinely fixed-size final surface still
  /// settles as the tile's own window. A state with no owned window at all is
  /// also deferred: a splash that closes before the real window appears must
  /// not end the gather early.
  bool _shouldDeferSettleForFixedSize() {
    if (!_launchOrigin) {
      return false;
    }
    final startedAt = _launchGatherStartedAt;
    if (startedAt == null) {
      return false;
    }
    if (DateTime.now().difference(startedAt).inMilliseconds >=
        MAX_SPLASH_GATHER_TIME_MS) {
      return false;
    }
    return !_hasResizableOwnedWindow;
  }

  /// Whether this tile currently owns at least one resizable native window.
  bool get _hasResizableOwnedWindow => _metaWindowSubscriptions.keys.any(
    (metaWindowId) =>
        !ref.read(metaWindowStateProvider(metaWindowId)).isFixedSized,
  );

  /// Picks the displayed native window among the owned ones without arming any
  /// timer.
  void _recomputeDisplayedMetaWindow() {
    MetaWindowId? newDisplayedMetaWindowId;

    if (_metaWindowSubscriptions.isNotEmpty) {
      if (_metaWindowSubscriptions.length == 1) {
        newDisplayedMetaWindowId = _metaWindowSubscriptions.keys.first;
      } else {
        final metaWindowIdList = _metaWindowSubscriptions.keys.toList();
        final costs = metaWindowIdList.map((metaWindowId) {
          final metaWindow = ref.read(metaWindowStateProvider(metaWindowId));
          return _displayCost(metaWindow);
        }).toList();
        final totals = [
          for (final cost in costs) cost.cost.total + cost.fixedSizePenalty,
        ];
        final minCost = totals.reduce(min);
        newDisplayedMetaWindowId = metaWindowIdList[totals.indexOf(minCost)];
      }
    }

    if (newDisplayedMetaWindowId != _displayedMetaWindowId) {
      final hadDisplayedWindow = _displayedMetaWindowId != null;
      _displayedMetaWindowId = newDisplayedMetaWindowId;
      print('new displayed meta window: $_displayedMetaWindowId');
      _recordDisplayDecision(_displayedMetaWindowId);
      onCurrentlyDisplayedMetaWindowChanged(_displayedMetaWindowId);
      if (hadDisplayedWindow && newDisplayedMetaWindowId == null) {
        // The window the tile was showing has left. If the tile now owns no
        // window and a single extractable dialog, that dialog is the
        // application's real window mistakenly attached as a dialog (Sweet
        // Home 3D). Promote it instead of leaving the tile empty. Deferred: the
        // promotion attaches a window back to this tile and would re-enter the
        // display recomputation.
        unawaited(_promoteSoleDialogWhenIdle());
      }
    }

    // A settled single-window tile adopts the displayed window's identity even
    // when the displayed id did not change. At the burst settle the tile flips
    // from launch origin to settled while keeping the same window; missing that
    // adoption would leave `_matchingInfo` stale relative to the title the tile
    // actually shows, and the next burst would then swap siblings.
    final displayedMetaWindowId = _displayedMetaWindowId;
    if (displayedMetaWindowId != null && _canAdoptDisplayedIdentity) {
      _syncMatchingInfo(
        ref.read(metaWindowStateProvider(displayedMetaWindowId)),
      );
    }
  }

  /// Promotes a sole extractable dialog to this tile once the tile has no
  /// displayed window left (see
  /// [WindowManager.promoteSoleExtractableDialogForTile]).
  ///
  /// Deferred by a microtask so the promotion's `addMetaWindow` does not
  /// re-enter the display recomputation that scheduled it. Re-checks the tile
  /// is still empty and mounted before promoting.
  Future<void> _promoteSoleDialogWhenIdle() async {
    await Future<void>.delayed(Duration.zero);
    if (!ref.mounted || _metaWindowSubscriptions.isNotEmpty) {
      return;
    }
    ref
        .read(windowManagerProvider.notifier)
        .promoteSoleExtractableDialogForTile(state.windowId);
  }

  /// Display-selection cost for one owned native window.
  ///
  /// This is the matcher's identity cost plus [_fixedSizeDisplayPenalty] for a
  /// fixed-size window. The penalty only orders windows *within* this tile
  /// (the matcher's ordinary matching and the sibling redistribution use the
  /// unpenalised cost): when a tile owns both a fixed-size helper and the
  /// application's real window, the real one is displayed and the helper is
  /// the better leftover to turn into a dialog.
  ({MatchingCost cost, int fixedSizePenalty}) _displayCost(
    MetaWindow metaWindow,
  ) {
    final cost = windowMatchingCost(
      MatchingInfo.fromMetaWindow(metaWindow),
      getMatchingInfo(),
      state,
    );
    return (
      cost: cost,
      fixedSizePenalty: metaWindow.isFixedSized ? _fixedSizeDisplayPenalty : 0,
    );
  }

  /// Records a step of the launch gather ([MatchingDecision.burst]).
  void _recordBurstDecision(String phase) => recordMatchingDecision(
    ref,
    () => MatchingDecision.burst(
      windowId: windowIdKey(state.windowId),
      phase: phase,
      settleWaitMs: _settleWait.inMilliseconds,
    ),
  );

  /// Records which owned window the tile chose to display, with the cost and
  /// fixed-size penalty of each candidate (debug recorder only).
  void _recordDisplayDecision(MetaWindowId? displayed) {
    recordMatchingDecision(
      ref,
      () => MatchingDecision.display(
        windowId: windowIdKey(state.windowId),
        displayedWindowId: displayed,
        owned: [
          for (final metaWindowId in _metaWindowSubscriptions.keys)
            _displayCostEntry(metaWindowId),
        ],
      ),
    );
  }

  Map<String, Object?> _displayCostEntry(MetaWindowId metaWindowId) {
    final metaWindow = ref.read(metaWindowStateProvider(metaWindowId));
    final cost = _displayCost(metaWindow);
    return {
      'metaWindowId': metaWindowId,
      'cost': cost.cost.toJson(),
      'fixedSizePenalty': cost.fixedSizePenalty,
    };
  }

  /// Whether the displayed window may become the tile's matching identity.
  ///
  /// Only a settled, single-window tile adopts it. During a launch burst the
  /// origin gathers several windows and the displayed one is transient;
  /// adopting it then would overwrite the tile's stored title before the
  /// redistribution could match windows against it. A multi-window tile is
  /// likewise still dispatching.
  bool get _canAdoptDisplayedIdentity =>
      !_launchOrigin && _metaWindowSubscriptions.length == 1;

  /// Mirrors the displayed native window's identity into the tile's matching
  /// info, so ownership decisions — and the next burst — match against the
  /// title the tile actually shows.
  ///
  /// The tile's own desktop-entry `appId` and the gather `waitingForAppSince`
  /// are preserved: a tile keeps its application identity and, while it is
  /// empty, the identity of the last window it displayed (so a relaunch finds
  /// it again). A generic startup title (the application name before the
  /// renderer restored the document) is never adopted over a specific stored
  /// title: it carries no durable identity and would erase the discriminator
  /// the late title re-association needs.
  void _syncMatchingInfo(MetaWindow metaWindow) {
    _matchingInfo = _matchingInfo.copyWith(
      title: isGenericTitle(metaWindow.title, _matchingInfo.title)
          ? _matchingInfo.title
          : metaWindow.title,
      windowClass: metaWindow.windowClass,
      startupId: metaWindow.startupId,
      pid: metaWindow.pid,
    );
  }

  /// Ends the launch gather and decides ownership by title.
  ///
  /// Runs once the burst has settled, when titles are final: the origin
  /// redistributes what it gathered, then reopens a window for itself if it
  /// lost everything it had received. A launch that produced no window is left
  /// alone.
  void _finalizeLaunchBurst() {
    if (!_launchOrigin) {
      return;
    }

    // Titles have settled: matching is by identity from here on.
    _matchingInfo = _matchingInfo.copyWith(waitingForAppSince: null);
    // Clear the origin before redistributing so a throw cannot leave the tile
    // gathering forever; the reopen branch below re-arms it when needed.
    _launchOrigin = false;
    _launchGatherStartedAt = null;
    final burstWindows = _metaWindowSubscriptions.keys.toList();
    final reopened = _settledBurst;
    final identities = reopened?.identities ?? _applicationIdentities();
    _settledBurst = SettledLaunchBurst(
      settledAt: DateTime.now(),
      identities: identities,
      pids: {
        ...?reopened?.pids,
        for (final metaWindowId in burstWindows)
          ref.read(metaWindowStateProvider(metaWindowId)).pid,
      },
      windows: {...?reopened?.windows, ...burstWindows},
    );
    _recordGapTimer?.cancel();
    _recordGapTimer = Timer(
      const Duration(milliseconds: MAX_LATE_WINDOW_TIME_MS),
      _endLaunchMeasure,
    );
    if (reopened == null) {
      _redistributeOwnedMetaWindows();
    } else {
      _redistributeReopenedBurst(identities);
    }
    _registerBurstForTitleReassociation(_settledBurst!.windows);
    _recordBurstDecision('settled');

    // To other tiles, just now or before the wait for a late window: windows
    // that closed while the burst was gathering are not to be opened again.
    final lostEverything =
        _metaWindowSubscriptions.isEmpty &&
        (burstWindows.isNotEmpty || _isAwaitingLateWindow);

    if (lostEverything &&
        _everOwnedWindow &&
        _everOwnedResizableWindow &&
        _reopenAttempts < _maxLaunchReopenAttempts) {
      if (!_wasAlreadyRunning && !_isAwaitingLateWindow) {
        // The application is still restoring its session: this tile's own
        // window may just be late. Launching again now would open another.
        _isAwaitingLateWindow = true;
        _launchOrigin = true;
        _matchingInfo = _matchingInfo.copyWith(
          waitingForAppSince: DateTime.now(),
        );
        _debouncedTimer?.cancel();
        _debouncedTimer = Timer(maxLaunchSettleWait, _finalizeLaunchBurst);
        return;
      }
      _isAwaitingLateWindow = false;
      ref.read(launchEventsProvider).take(state.windowId);
      _reopenAttempts++;
      _launchOrigin = true;
      _launchGatherStartedAt = DateTime.now();
      _everOwnedWindow = false;
      _everOwnedResizableWindow = false;
      matchingLog.info(
        'Launched tile ${state.windowId} lost all its windows to '
        'better-matching siblings; reopening one',
      );
      _recordBurstDecision('reopened');
      unawaited(launchSelf());
      return;
    }
    _everOwnedWindow = false;
    _everOwnedResizableWindow = false;
  }

  /// Gathers [metaWindowId], a window of this tile's launch that came after
  /// its burst settled: the burst is gathering again, and what it holds is
  /// redistributed once quiet.
  void gatherLateWindow(MetaWindowId metaWindowId) {
    final identity = _settledBurst?.identities[state.windowId];
    _launchOrigin = true;
    _launchGatherStartedAt = DateTime.now();
    // What the tile stood for when it was launched, not the window it got.
    _matchingInfo = (identity ?? _matchingInfo).copyWith(
      waitingForAppSince: DateTime.now(),
    );
    matchingLog.info(
      'Window $metaWindowId came after the launch burst of ${state.windowId} '
      'settled (waited ${_settleWait.inMilliseconds} ms); gathering it again',
    );
    _recordBurstDecision('lateWindow');
    addMetaWindow(metaWindowId);
  }

  /// What each tile of the application stands for.
  Map<WindowId, MatchingInfo> _applicationIdentities() {
    final engine = ref.read(matchingEngineProvider.notifier);
    return {
      for (final tile in engine.tilesOfApplication(state.properties.appId))
        tile: engine.matchingInfoFor(tile),
    };
  }

  /// Redistributes what a reopened burst holds, comparing its windows with
  /// what the other tiles stood for before the launch ([identities]) rather
  /// than with the windows they got since.
  void _redistributeReopenedBurst(Map<WindowId, MatchingInfo> identities) {
    final engine = ref.read(matchingEngineProvider.notifier);
    // Read again after the redistribution, which may close a tile.
    List<WindowId> openSiblings() {
      final open = ref.read(windowManagerProvider).windows;
      return [
        for (final tile in identities.keys)
          if (tile != state.windowId && open.contains(tile)) tile,
      ];
    }

    final current = <WindowId, MatchingInfo>{};
    for (final tile in openSiblings()) {
      current[tile] = engine.matchingInfoFor(tile);
      engine.restoreMatchingIdentity(tile, identities[tile]!);
    }
    _redistributeOwnedMetaWindows();
    for (final tile in openSiblings()) {
      if (engine.ownerTileOwnsNoWindow(tile)) {
        // Its window closed meanwhile: it stands for that one.
        engine.restoreMatchingIdentity(tile, current[tile]!);
      } else {
        engine.adoptDisplayedIdentity(tile);
      }
    }
  }

  /// Takes back [identity], except for the launch it may be waiting for.
  void restoreMatchingIdentity(MatchingInfo identity) {
    _matchingInfo = identity.copyWith(
      waitingForAppSince: _matchingInfo.waitingForAppSince,
    );
  }

  /// Takes the identity of the displayed window, if the tile is settled.
  void adoptDisplayedIdentity() => _recomputeDisplayedMetaWindow();

  /// Ends the measure of the launch, once no window can reopen its burst
  /// anymore, and remembers its longest gap ([longestLaunchGap]). One from a
  /// private tile leaves no trace.
  void _endLaunchMeasure() {
    _recordGapTimer = null;
    final events = ref.read(launchEventsProvider).take(state.windowId);
    final identities =
        _settledBurst?.identities.values ?? const <MatchingInfo>[];
    if (!_launchOrigin) {
      _settledBurst = null;
    }
    final window = state;
    if (window is ApplicationTile && window.private) {
      return;
    }
    final owners = ref.read(metaWindowWindowMapProvider);
    final longest = longestLaunchGap(
      events,
      [for (final identity in identities) identity.title],
      onTiles: {
        for (final MapEntry(key: metaWindowId, value: owner) in owners.entries)
          if (owner is! DialogWindowId) metaWindowId,
      },
    );
    if (longest == null) {
      return;
    }
    final appId = state.properties.appId;
    ref
        .read(launchBurstTimingStateProvider.notifier)
        .recordGap(appId, longest, alreadyRunning: _wasAlreadyRunning);
    final next = ref
        .read(launchBurstTimingStateProvider)
        .settleWait(appId, alreadyRunning: _wasAlreadyRunning);
    matchingLog.info(
      'Windows and titles of "$appId" came at most '
      '${longest.inMilliseconds} ms apart '
      '(alreadyRunning=$_wasAlreadyRunning); next launch waits '
      '${next.inMilliseconds} ms',
    );
  }

  /// Records where the settled burst spread its windows, so a window whose
  /// title is still generic may move among these tiles once its specific title
  /// arrives (see [TitleReassociation]).
  ///
  /// Only windows that cannot be told apart yet are registered: an empty
  /// title, or one that is generic relative to another burst tile's stored
  /// title (`Code - OSS` against `opencode - veshell - Code - OSS`). The check
  /// is against the *other* tiles, so a window on a fresh tile that stores the
  /// same application name still qualifies. A window that already has a
  /// specific title, or that became a dialog, is left out.
  void _registerBurstForTitleReassociation(
    Iterable<MetaWindowId> burstWindows,
  ) {
    final windowMap = ref.read(metaWindowWindowMapProvider);
    final engine = ref.read(matchingEngineProvider.notifier);
    final placed = <MetaWindowId, WindowId>{};
    final tiles = <WindowId>{state.windowId};
    for (final metaWindowId in burstWindows) {
      final owner = windowMap.get(metaWindowId);
      if (owner == null || owner is DialogWindowId) {
        continue;
      }
      placed[metaWindowId] = owner;
      tiles.add(owner);
    }
    if (tiles.length < 2) {
      return;
    }
    final storedTitles = {
      for (final tile in tiles) tile: engine.matchingInfoFor(tile).title,
    };
    final undecided = placed.entries
        .where((entry) {
          final title = ref.read(metaWindowStateProvider(entry.key)).title;
          if (title == null || title.trim().isEmpty) {
            return true;
          }
          return storedTitles.entries.any(
            (stored) =>
                stored.key != entry.value &&
                isGenericTitle(title, stored.value),
          );
        })
        .map((entry) => entry.key);
    ref
        .read(titleReassociationProvider.notifier)
        .registerBurst(undecided, tiles);
  }

  /// Redistributes the native windows this tile owns so each lands on its best
  /// home.
  ///
  /// Ownership is decided by identity, principally the title: a sibling that
  /// matches a window better (strictly lower cost) wins it, strongest match
  /// first, destinations deduped. A window left without a better home spreads
  /// to an empty same-app sibling; only when no sibling is free does a leftover
  /// become a dialog of this tile. The displayed window is included — no tile,
  /// launched or not, keeps a window it does not fit.
  void _redistributeOwnedMetaWindows() {
    final owned = _metaWindowSubscriptions.keys.toList()..sort();
    if (owned.isEmpty) {
      return;
    }

    final taken = <WindowId>{state.windowId};
    _recomputeDisplayedMetaWindow();

    // 1. Move each window to a strictly better sibling, recomputing the best
    //    available destination after every move so a taken one falls through to
    //    the next best.
    final remaining = owned.toSet();
    final engine = ref.read(matchingEngineProvider.notifier);
    while (remaining.isNotEmpty) {
      final plans = <(MetaWindowId, WindowId, MatchingCost)>[];
      for (final metaWindowId in remaining) {
        final (other, otherCost) = engine.findBestOrdinarySiblingFor(
          metaWindowId,
          excludedWindowIds: taken.toList(),
        );
        if (other == null || otherCost == null) {
          continue;
        }
        final metaWindow = ref.read(metaWindowStateProvider(metaWindowId));
        // Identity only: the gather `waiting` bonus is excluded so a sibling
        // that is still gathering cannot outrank this just-settled tile.
        final ownerCost = windowMatchingCost(
          MatchingInfo.fromMetaWindow(metaWindow),
          getMatchingInfo(),
          state,
          includeWaiting: false,
        );
        if (otherCost.total < ownerCost.total) {
          matchingLog.info(
            'Sibling move: ${metaWindow.id} '
            '(app="${metaWindow.appId}", pid=${metaWindow.pid}, '
            'title="${metaWindow.title}") '
            '${state.windowId} -> $other '
            'owner=$ownerCost sibling=$otherCost '
            '(owner title="${getMatchingInfo().title}", '
            'sibling title="${engine.matchingInfoFor(other).title}")',
          );
          plans.add((metaWindowId, other, otherCost));
        }
      }
      if (plans.isEmpty) {
        break;
      }
      plans.sort((a, b) {
        final byCost = a.$3.total.compareTo(b.$3.total);
        return byCost != 0 ? byCost : a.$1.compareTo(b.$1);
      });
      var movedAny = false;
      for (final plan in plans) {
        if (taken.contains(plan.$2)) {
          continue;
        }
        _moveMetaWindow(plan.$1, plan.$2, reason: 'sibling', cost: plan.$3);
        taken.add(plan.$2);
        remaining.remove(plan.$1);
        movedAny = true;
      }
      if (!movedAny) {
        break;
      }
    }

    _recomputeDisplayedMetaWindow();

    // 2. A leftover spreads to an empty same-app sibling; when none is free it
    //    has no home and becomes a dialog.
    final leftovers =
        _metaWindowSubscriptions.keys
            .where((metaWindowId) => metaWindowId != _displayedMetaWindowId)
            .toList()
          ..sort();
    for (final metaWindowId in leftovers) {
      final appId = ref.read(metaWindowStateProvider(metaWindowId)).appId ?? '';
      final emptySibling = ref
          .read(matchingEngineProvider.notifier)
          .findEmptySiblingForApp(appId, excludedWindowIds: taken.toList());
      if (emptySibling != null) {
        _moveMetaWindow(metaWindowId, emptySibling, reason: 'emptySibling');
        taken.add(emptySibling);
      } else {
        _makeDialog(metaWindowId);
      }
    }
  }

  /// Moves one of this tile's native windows to [destination].
  ///
  /// Public entry point for the matcher's late title re-association: like the
  /// settle redistribution, the window is detached silently (the destination
  /// takes ownership immediately) so the move is never routed back here.
  void moveMetaWindowTo(
    MetaWindowId metaWindowId,
    WindowId destination, {
    required String reason,
    MatchingCost? cost,
  }) {
    _moveMetaWindow(metaWindowId, destination, reason: reason, cost: cost);
    // Unlike the redistribution, nothing re-runs the display selection here:
    // without it this tile would keep rendering the window it just gave away.
    _onMetaWindowsChanges();
  }

  void _moveMetaWindow(
    MetaWindowId metaWindowId,
    WindowId destination, {
    required String reason,
    MatchingCost? cost,
  }) {
    recordMatchingDecision(
      ref,
      () => MatchingDecision.move(
        windowId: windowIdKey(state.windowId),
        metaWindowId: metaWindowId,
        toWindowId: windowIdKey(destination),
        reason: reason,
        cost: cost?.toJson(),
      ),
    );
    removeMetaWindow(metaWindowId, shouldNotify: false);
    switch (destination) {
      case ApplicationTileId():
        ref
            .read(applicationTileStateProvider(destination).notifier)
            .addMetaWindow(metaWindowId);
      case EphemeralWindowId():
        ref
            .read(ephemeralWindowStateProvider(destination).notifier)
            .addMetaWindow(metaWindowId);
      case _:
    }
  }

  void _makeDialog(MetaWindowId metaWindowId) {
    print('Creating new dialog window for metaWindow $metaWindowId');
    recordMatchingDecision(
      ref,
      () => MatchingDecision.dialog(
        windowId: windowIdKey(state.windowId),
        metaWindowId: metaWindowId,
      ),
    );
    removeMetaWindow(metaWindowId, shouldNotify: false);
    ref
        .read(windowManagerProvider.notifier)
        .createDialogWindowForMetaWindow(metaWindowId, state.windowId);
  }

  void removeMetaWindow(MetaWindowId metaWindowId, {bool shouldNotify = true}) {
    _closeMetaWindowSubscription(metaWindowId);
    ref.read(metaWindowWindowMapProvider.notifier).unset(metaWindowId);
    if (shouldNotify) {
      _onMetaWindowsChanges();
    }
  }

  /// Marks this tile as created by the matcher for a native window instead of
  /// by the user (a launcher placeholder). Such a tile only exists to show that
  /// window, so it can be disposed when the window is re-homed before the tile
  /// is ever used.
  void markAutoCreatedForMatching() {
    _autoCreatedForMatching = true;
  }

  /// Detaches [metaWindowId] because a late relation is re-routing it into a
  /// dialog of another tile.
  ///
  /// Unlike a silent move, the tile stays behind: drop the window from its
  /// *displayed* set — keeping it would leave this tile rendering a window it
  /// no longer owns, shown twice while the new owner holds it and then blank
  /// (reading the destroyed MetaWindowState) once that owner closes it — and
  /// dispose the tile when the matcher created it for that window and it now
  /// owns nothing, so the reroute does not strand a placeholder the user never
  /// asked for. A tile the user created, or one that still owns another window,
  /// is left in place.
  void detachForReroute(MetaWindowId metaWindowId) {
    removeMetaWindow(metaWindowId, shouldNotify: false);
    _recomputeDisplayedMetaWindow();
    if (_autoCreatedForMatching && _metaWindowSubscriptions.isEmpty) {
      removeWindow();
    }
  }

  /// Identity watchers mirroring compositor property patches into the
  /// scheduler: only fields the matcher consumes re-trigger the display
  /// selection, geometry churn does not re-route windows.
  ///
  /// The displayed surface additionally streams property updates to
  /// [onMetaWindowDisplayedPropertiesChanged] (title, pid... used by the
  /// persisted representation) and into the tile's matching info, so a title
  /// that changes while displayed also updates ownership.
  void _listenForMetaWindowChanges(MetaWindowId surfaceId) {
    _closeMetaWindowSubscription(surfaceId);

    _metaWindowSubscriptions[surfaceId] = ref.listen(
      metaWindowStateProvider(surfaceId),
      (previous, next) {
        if (previous != null && previous.title != next.title) {
          ref.read(launchEventsProvider).recordTitle(surfaceId, next.title);
        }
        // A restored window reports the application name first and its
        // workspace title seconds later. Re-decide ownership on that title
        // change before the tile adopts anything, while the specific stored
        // identities are still available.
        if (previous != null &&
            previous.title != next.title &&
            surfaceId == _displayedMetaWindowId &&
            !_launchOrigin) {
          _maybeReassociateAfterTitleChange(surfaceId);
        }
        if (previous == null ||
            previous.appId != next.appId ||
            previous.title != next.title ||
            previous.windowClass != next.windowClass ||
            previous.startupId != next.startupId ||
            previous.pid != next.pid ||
            previous.mapped != next.mapped ||
            previous.parent != next.parent ||
            previous.activatedBy != next.activatedBy) {
          _onMetaWindowsChanges();
        }
        // The re-association above may have moved this window to a sibling.
        if (surfaceId == _displayedMetaWindowId &&
            ref.read(metaWindowWindowMapProvider).get(surfaceId) ==
                state.windowId) {
          onMetaWindowDisplayedPropertiesChanged(next);
        }
      },
    );
  }

  /// Re-runs the by-title ownership decision for a displayed burst window
  /// whose title changed while its ownership is still provisional.
  ///
  /// The launch burst may have spread the window before its renderer restored
  /// the specific title (VS Code opens every restored window as `Code - OSS`
  /// first). Only windows registered with a generic title at the settle are
  /// pending (see [_registerBurstForTitleReassociation]); a window whose title
  /// was already specific, or that the user worked in, never moves.
  ///
  /// The entry survives a comparison that does not move the window: the first
  /// specific title can be transient (`zsh - veshell - Code - OSS` before
  /// `opencode - veshell - Code - OSS`), so later titles keep their chance
  /// until the window expires.
  void _maybeReassociateAfterTitleChange(MetaWindowId metaWindowId) {
    final pending = ref.read(titleReassociationProvider.notifier);
    final burstTiles = pending.pendingTilesFor(metaWindowId);
    if (burstTiles == null) {
      return;
    }
    final title = ref.read(metaWindowStateProvider(metaWindowId)).title;
    if (title == null || isGenericTitle(title, _matchingInfo.title)) {
      // Still the application name: nothing to discriminate on yet.
      return;
    }
    final moved = ref
        .read(matchingEngineProvider.notifier)
        .reassociateMetaWindow(metaWindowId, burstTiles: burstTiles);
    if (moved) {
      pending.cancel(metaWindowId);
    }
  }

  /// Launches the desktop entry this tile stands for, attributing anything
  /// the application starts to this tile.
  ///
  /// Requires the tile's persisted `appId` to resolve to a desktop entry.
  /// Custom-command launches live in `ApplicationTileState` (they use the
  /// custom exec string instead).
  Future<Process?> launchSelf() async {
    final entry = await ref.read(
      localizedDesktopEntryForIdProvider(state.properties.appId).future,
    );

    if (entry == null) {
      matchingLog.info(
        'Cannot launch tile ${state.windowId}: appId '
        '"${state.properties.appId}" does not resolve to a desktop entry',
      );
      return null;
    }
    return ref
        .read(appLaunchProvider.notifier)
        .launchApplication(
          LaunchConfig.fromDesktopEntry(entry.desktopEntry),
          trackedWindowId: state.windowId,
        );
  }

  void onMetaWindowDisplayedPropertiesChanged(MetaWindow metaWindow);

  void onCurrentlyDisplayedMetaWindowChanged(MetaWindowId? metaWindowId);

  MatchingInfo getMatchingInfo() => _matchingInfo;

  /// Whether this tile is the origin of an in-flight launch burst, i.e. still
  /// gathering the windows the launch produced. While it is true, relations
  /// (`activatedBy`, provenance, process sibling) stay owner hints and must not
  /// turn a sibling window into a dialog; the burst needs to gather and
  /// redistribute first. Cleared at the burst settle
  /// ([_finalizeLaunchBurst]).
  bool get isGatheringLaunch => _launchOrigin;

  void waitForSurface(int? pid) {
    _matchingInfo = _matchingInfo.copyWith(
      waitingForAppSince: DateTime.now(),
      pid: pid,
    );
    // A fresh user launch resets the burst state; an internal reopen (see
    // [_finalizeLaunchBurst]) keeps it so the reopen cannot loop. A launch
    // that never produced a window is still gathering, and starts over too.
    final isReopening = _everOwnedWindow || _reopenAttempts > 0;
    if (!_launchOrigin || !isReopening) {
      _everOwnedWindow = false;
      _everOwnedResizableWindow = false;
      _reopenAttempts = 0;
      _forgetLaunchBurst();
      final appId = state.properties.appId;
      _wasAlreadyRunning = ref
          .read(matchingEngineProvider.notifier)
          .hasOpenWindowOf(appId);
      _settleWait = ref
          .read(launchBurstTimingStateProvider)
          .settleWait(appId, alreadyRunning: _wasAlreadyRunning);
      matchingLog.info(
        'Launch of "$appId" on ${state.windowId} settles after '
        '${_settleWait.inMilliseconds} ms '
        '(alreadyRunning=$_wasAlreadyRunning)',
      );
      _recordBurstDecision('gathering');
    } else if (_isAwaitingLateWindow) {
      // The user launched it again meanwhile.
      _isAwaitingLateWindow = false;
      _debouncedTimer?.cancel();
      _debouncedTimer = null;
    }
    _launchOrigin = true;
    _launchGatherStartedAt = DateTime.now();
  }

  /// Drops what is kept of the latest launch burst: no window reopens it.
  void _forgetLaunchBurst() {
    _recordGapTimer?.cancel();
    _recordGapTimer = null;
    _settledBurst = null;
    _isAwaitingLateWindow = false;
    _lastLaunchWindowAt = null;
    if (ref.mounted) {
      ref.read(launchEventsProvider).take(state.windowId);
    }
  }

  /// Ends an in-flight launch gather without dispatching or reopening.
  ///
  /// Used when the application itself removed a window (a hand-off such as a
  /// password-safe unlock window closing before its main window maps): the
  /// tile keeps waiting for the next surface, but the disappearance must not
  /// be mistaken for a burst that lost every window and relaunch the
  /// application.
  void abandonLaunchGather() {
    _debouncedTimer?.cancel();
    _debouncedTimer = null;
    _launchOrigin = false;
    _launchGatherStartedAt = null;
    _everOwnedWindow = false;
    _everOwnedResizableWindow = false;
    _forgetLaunchBurst();
    _matchingInfo = _matchingInfo.copyWith(waitingForAppSince: null);
  }

  void onMetaWindowRemoved(MetaWindowId metaWindowId) {
    removeMetaWindow(metaWindowId);
  }

  void _closeMetaWindowSubscription(MetaWindowId metaWindowId) {
    final subscription = _metaWindowSubscriptions[metaWindowId];
    if (subscription != null) {
      subscription.close();
      _metaWindowSubscriptions.remove(metaWindowId);
    }
  }

  void dispose() {
    _keepAliveLink?.close();
    _debouncedTimer?.cancel();
    _debouncedTimer = null;
    _forgetLaunchBurst();
  }

  void closeWindow() {
    for (final metaWindowId in _metaWindowSubscriptions.keys) {
      ref.read(metaWindowStateProvider(metaWindowId).notifier).requestToClose();
    }
  }

  void removeWindow();
}
