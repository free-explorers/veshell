import 'dart:math' as math;

/// How long a use (a launch, a visit) takes to weigh half as much: a habit
/// that stops fades out within weeks.
///
/// Shared by all that is ranked together, so that their weights compare.
const frecencyHalfLife = Duration(days: 7);

/// The weight [score], measured at [since], as of [now].
double frecencyAt(
  double score, {
  required DateTime since,
  required DateTime now,
}) {
  final elapsed = now.difference(since);
  if (elapsed <= Duration.zero) {
    return score;
  }
  return score *
      math.pow(0.5, elapsed.inMilliseconds / frecencyHalfLife.inMilliseconds);
}
