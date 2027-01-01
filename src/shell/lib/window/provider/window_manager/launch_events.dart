import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/window/model/launch_burst_timing.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/window_manager/matching_utils.dart';

part 'launch_events.g.dart';

/// What happened in a launch: a window came, or changed title.
typedef LaunchEvent = ({
  DateTime at,
  MetaWindowId metaWindowId,
  String? title,

  /// Whether the window came, rather than changed title.
  bool isArrival,

  /// Whether the window came once the burst had already settled.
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
///   Its later ones (a page loading, an unread count) decide nothing, nor does
///   the application's name while a tile stores a title that contains it.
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
        !identified.contains(event.metaWindowId) &&
        !storedTitles.any((stored) => isGenericTitle(event.title, stored)) &&
        storedTitles.any(
          (stored) => titleIdentifiesWindow(stored, event.title),
        );
    if (isFirstMatch) identified.add(event.metaWindowId);
    final decides = event.isArrival
        ? !event.isLate || onTiles.contains(event.metaWindowId)
        : isFirstMatch;
    if (decides && index > 0) decided = longest;
  }
  return decided;
}

/// The events of the launches being measured, by the tile launched.
///
/// Apart from the tiles: a window leaves the one that was launched for its
/// own, and still belongs to that launch.
class LaunchEvents {
  final Map<WindowId, List<LaunchEvent>> _events = {};
  final Map<MetaWindowId, WindowId> _origins = {};

  /// [metaWindowId] came with the launch of [origin].
  void recordWindow(
    WindowId origin,
    MetaWindowId metaWindowId,
    String? title, {
    required bool isLate,
  }) {
    _origins[metaWindowId] = origin;
    (_events[origin] ??= []).add((
      at: DateTime.now(),
      metaWindowId: metaWindowId,
      title: title,
      isArrival: true,
      isLate: isLate,
    ));
  }

  /// [metaWindowId] changed title, which only counts if it came with a launch
  /// being measured.
  void recordTitle(MetaWindowId metaWindowId, String? title) {
    final origin = _origins[metaWindowId];
    if (origin == null) return;
    _events[origin]?.add((
      at: DateTime.now(),
      metaWindowId: metaWindowId,
      title: title,
      isArrival: false,
      isLate: false,
    ));
  }

  /// Ends the measure of the launch of [origin], and returns its events.
  List<LaunchEvent> take(WindowId origin) {
    _origins.removeWhere((_, tile) => tile == origin);
    return _events.remove(origin) ?? const [];
  }
}

@Riverpod(keepAlive: true)
LaunchEvents launchEvents(Ref ref) => LaunchEvents();
