import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/window/provider/window_manager/matching_utils.dart';

part 'launch_burst_timing.serializable.freezed.dart';
part 'launch_burst_timing.serializable.g.dart';

/// The shortest quiet time that ends a launch burst, and the one an
/// application starts with: too short for some, which a late window corrects
/// (see `MatchingEngine.reopenLaunchBurstFor`) and the next launches learn.
const minLaunchSettleWait = Duration(milliseconds: 200);

/// The longest quiet time a launch burst is given, whatever was measured: the
/// windows beyond the first stay hidden meanwhile. One that comes later still
/// reopens the burst.
const maxLaunchSettleWait = Duration(milliseconds: 1500);

/// How much longer than the longest measured gap a burst waits.
const _gapHeadroom = 1.5;

/// How many launches are remembered, of each kind.
const _rememberedLaunches = 10;

/// What happened in a launch: a window came, or changed title.
typedef LaunchEvent = ({
  DateTime at,
  MetaWindowId metaWindowId,
  String? title,

  /// Whether the window came, rather than changed title.
  bool isArrival,

  /// Whether the burst had already settled.
  bool isLate,
});

/// The longest quiet time a launch's burst had to outlast to have what decides
/// where its windows go: all of them, and the titles that tell them apart.
///
/// What decides is:
/// - a window. One that came late may have been opened by the user: it only
///   counts if it ended on a tile ([onTiles]) rather than as a dialog. Its
///   title does not matter, as some applications never restore them;
/// - the title that first matches a tile's ([storedTitles]), for each window.
///   Its later ones (a page loading, an unread count) decide nothing.
///
/// Any event starts the wait again, so all the gaps up to the last deciding
/// one count, those between passing titles ("New Tab") included. A gap over
/// [maxLaunchSettleWait] ends the measure: no wait covers it, nor reaches what
/// follows, and a longer one would only hide windows for nothing.
Duration? longestLaunchGap(
  List<LaunchEvent> events,
  Iterable<String?> storedTitles, {
  required Set<MetaWindowId> onTiles,
}) {
  final identified = <MetaWindowId>{};
  // Up to the current event, and up to the last deciding one.
  var longest = Duration.zero;
  Duration? decided;
  for (final (index, event) in events.indexed) {
    if (index > 0) {
      final gap = event.at.difference(events[index - 1].at);
      if (gap > maxLaunchSettleWait) break;
      if (gap > longest) longest = gap;
    }
    final isFirstMatch =
        storedTitles.any(
          (stored) => titleIdentifiesWindow(stored, event.title),
        ) &&
        identified.add(event.metaWindowId);
    final decides = event.isArrival
        ? !event.isLate || onTiles.contains(event.metaWindowId)
        : isFirstMatch;
    if (decides && index > 0) decided = longest;
  }
  return decided;
}

/// The longest gap ([longestLaunchGap]) of each of an application's latest
/// launches, in milliseconds, oldest first.
///
/// A launch that starts the application restores a session, slowly; one of an
/// application already running opens a window or two. They are kept apart, so
/// that many of the latter never push the former out.
@freezed
abstract class LaunchGaps with _$LaunchGaps {
  const factory LaunchGaps({
    @Default(IListConst<int>([])) IList<int> firstLaunch,
    @Default(IListConst<int>([])) IList<int> alreadyRunning,
  }) = _LaunchGaps;

  factory LaunchGaps.fromJson(Map<String, dynamic> json) =>
      _$LaunchGapsFromJson(json);
}

/// How far apart the windows and titles of each application's launches come,
/// by app id.
@freezed
abstract class LaunchBurstTiming with _$LaunchBurstTiming {
  const factory LaunchBurstTiming({
    @Default(IMapConst<String, LaunchGaps>({})) IMap<String, LaunchGaps> apps,
  }) = _LaunchBurstTiming;
  const LaunchBurstTiming._();

  factory LaunchBurstTiming.fromJson(Map<String, dynamic> json) =>
      _$LaunchBurstTimingFromJson(json);

  IList<int> _gapsOf(String appId, {required bool alreadyRunning}) {
    final gaps = apps[appId] ?? const LaunchGaps();
    return alreadyRunning ? gaps.alreadyRunning : gaps.firstLaunch;
  }

  /// How long a launch of [appId] must stay quiet before its burst settles:
  /// the longest gap of its latest launches, as the slowest is the one that
  /// matters, with headroom.
  Duration settleWait(String appId, {required bool alreadyRunning}) {
    final gaps = _gapsOf(appId, alreadyRunning: alreadyRunning);
    if (gaps.isEmpty) {
      return minLaunchSettleWait;
    }
    final longest = gaps.reduce((a, b) => a > b ? a : b);
    return Duration(
      milliseconds: (longest * _gapHeadroom).round().clamp(
        minLaunchSettleWait.inMilliseconds,
        maxLaunchSettleWait.inMilliseconds,
      ),
    );
  }

  /// The timing after a launch of [appId] whose longest gap was [gap].
  LaunchBurstTiming withGap(
    String appId,
    Duration gap, {
    required bool alreadyRunning,
  }) {
    final known = _gapsOf(
      appId,
      alreadyRunning: alreadyRunning,
    ).add(gap.inMilliseconds);
    final kept = known.length > _rememberedLaunches
        ? known.sublist(known.length - _rememberedLaunches)
        : known;
    final gaps = apps[appId] ?? const LaunchGaps();
    return copyWith(
      apps: apps.add(
        appId,
        alreadyRunning
            ? gaps.copyWith(alreadyRunning: kept)
            : gaps.copyWith(firstLaunch: kept),
      ),
    );
  }
}
