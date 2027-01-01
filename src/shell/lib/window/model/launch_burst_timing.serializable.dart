import 'dart:math';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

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

/// The longest gap (see `longestLaunchGap`) of each of an application's latest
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
  const LaunchGaps._();

  factory LaunchGaps.fromJson(Map<String, dynamic> json) =>
      _$LaunchGapsFromJson(json);

  IList<int> of({required bool alreadyRunning}) =>
      alreadyRunning ? this.alreadyRunning : firstLaunch;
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

  /// How long a launch of [appId] must stay quiet before its burst settles:
  /// the longest gap of its latest launches, as the slowest is the one that
  /// matters, with headroom.
  Duration settleWait(String appId, {required bool alreadyRunning}) {
    final gaps = apps[appId]?.of(alreadyRunning: alreadyRunning);
    if (gaps == null || gaps.isEmpty) {
      return minLaunchSettleWait;
    }
    final longest = gaps.reduce(max);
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
    final gaps = apps[appId] ?? const LaunchGaps();
    final known = gaps
        .of(alreadyRunning: alreadyRunning)
        .add(gap.inMilliseconds);
    final kept = known.length > _rememberedLaunches
        ? known.sublist(known.length - _rememberedLaunches)
        : known;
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
