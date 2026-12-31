import 'package:collection/collection.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/shared/util/frecency.dart';

part 'app_launch_history.serializable.freezed.dart';
part 'app_launch_history.serializable.g.dart';

/// Below this weight an application is forgotten: a single launch fades out
/// after about a month without another.
const _forgottenScore = 0.05;

/// The most applications remembered at once.
const _maxRemembered = 64;

/// How often, and how lately, an application was launched.
@freezed
abstract class AppLaunchScore with _$AppLaunchScore {
  const factory AppLaunchScore({
    /// The launches' weight as of [lastLaunch]: each launch adds one, and the
    /// total halves every [frecencyHalfLife].
    required double score,
    required DateTime lastLaunch,
  }) = _AppLaunchScore;
  const AppLaunchScore._();

  factory AppLaunchScore.fromJson(Map<String, dynamic> json) =>
      _$AppLaunchScoreFromJson(json);

  /// The weight as of [now].
  double scoreAt(DateTime now) =>
      frecencyAt(score, since: lastLaunch, now: now);
}

/// What was launched from the launchers, with its frecency: applications by
/// desktop file ID, bookmarks by the id of their launcher item.
@freezed
abstract class AppLaunchHistory with _$AppLaunchHistory {
  const factory AppLaunchHistory({
    // Defaulted so a file without it (written before the scores existed)
    // loads as an empty history rather than failing to decode.
    @Default(IMapConst<String, AppLaunchScore>({}))
    IMap<String, AppLaunchScore> scores,
  }) = _AppLaunchHistory;
  const AppLaunchHistory._();

  factory AppLaunchHistory.fromJson(Map<String, dynamic> json) =>
      _$AppLaunchHistoryFromJson(json);

  /// The history after a launch of [id] at [now]; the applications that faded
  /// out are dropped.
  AppLaunchHistory withLaunch(String id, DateTime now) {
    final launched = AppLaunchScore(
      score: (scores[id]?.scoreAt(now) ?? 0) + 1,
      lastLaunch: now,
    );
    final kept =
        [
              for (final MapEntry(:key, :value) in scores.entries)
                if (key != id && value.scoreAt(now) >= _forgottenScore)
                  (id: key, score: value),
            ]
            .sortedBy<num>((entry) => -entry.score.scoreAt(now))
            .take(_maxRemembered - 1);
    return AppLaunchHistory(
      scores: {
        id: launched,
        for (final entry in kept) entry.id: entry.score,
      }.lock,
    );
  }

  /// The weight of [id] as of [now], none if it is not remembered.
  double scoreOf(String id, DateTime now) => scores[id]?.scoreAt(now) ?? 0;

  /// The remembered applications, most used first as of [now].
  List<String> rankedIds(DateTime now) =>
      (scores.entries.toList()..sort(
            (a, b) => b.value.scoreAt(now).compareTo(a.value.scoreAt(now)),
          ))
          .map((entry) => entry.key)
          .toList();
}
