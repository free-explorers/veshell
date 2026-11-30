import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/settings/provider/state/focus_follows_mouse_setting.dart';

/// Calls [onFocus] when the pointer moves into [child], while the focus
/// follows the pointer (see [focusFollowsMouseSettingProvider]).
///
/// A still pointer never moves the focus, whatever comes under it:
///
/// - A [child] that slides under it (tiles navigated with the keyboard, a
///   swipe) takes the focus on the first motion once the slide is over, so one
///   that only passes by never does.
/// - A [child] that is only uncovered (the overview closing) leaves the focus
///   where it was put until the pointer comes in again, and so does a pointer
///   moving within the [child] it is already in.
///
/// A button held while the pointer moves in (a drag, a text selection) keeps
/// the focus too; it follows on the first motion after the release.
class FocusFollowsMouse extends HookConsumerWidget {
  const FocusFollowsMouse({
    required this.onFocus,
    required this.child,
    this.onEnter,
    super.key,
  });

  final VoidCallback onFocus;

  /// Called whenever the pointer is found to be in [child], whatever the
  /// setting and whether the pointer or [child] moved.
  final VoidCallback? onEnter;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The pointer is in, and its next motion focuses the child.
    final followsNextMotion = useRef(false);
    final region = useMemoized(() => _Region(context), [context]);
    useEffect(() {
      _regions.add(region);
      return () => _regions.remove(region);
    }, [region]);
    // Counts the visits of the pointer, to drop what an earlier one started.
    final visit = useRef(0);

    // Read here rather than watched: changing the setting changes nothing
    // until the pointer moves.
    bool isEnabled() => ref.read(focusFollowsMouseSettingProvider);

    // Lets the next motion focus the child once its slide is over, if it slid.
    Future<void> followOnceSettled() async {
      final currentVisit = visit.value;
      var last = region.origin;
      var slid = last != region.originAtLastExit;
      while (true) {
        SchedulerBinding.instance.scheduleFrame();
        await SchedulerBinding.instance.endOfFrame;
        if (!context.mounted || visit.value != currentVisit) {
          return;
        }
        final current = region.origin;
        if (current == last) {
          break;
        }
        slid = true;
        last = current;
      }
      if (slid) {
        followsNextMotion.value = true;
      }
    }

    return MouseRegion(
      onEnter: (event) {
        onEnter?.call();
        visit.value++;
        if (event.down) {
          followsNextMotion.value = true;
        } else if (SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.postFrameCallbacks) {
          // After a frame, the regions are checked against the new layout: the
          // pointer itself did not move.
          if (isEnabled()) {
            unawaited(followOnceSettled());
          }
        } else if (isEnabled()) {
          onFocus();
        }
      },
      // Hovering is moving without a button held.
      onHover: (event) {
        if (followsNextMotion.value) {
          followsNextMotion.value = false;
          if (isEnabled()) {
            onFocus();
          }
        }
      },
      onExit: (event) {
        visit.value++;
        followsNextMotion.value = false;
        if (isEnabled()) {
          for (final other in _regions) {
            other.originAtLastExit = other.origin;
          }
        }
      },
      child: child,
    );
  }
}

/// The regions on screen.
final _regions = <_Region>{};

/// Where a region is, to tell one that slid under the pointer from one that
/// was only uncovered. A scrolling row lets no pointer in until it stopped, so
/// a region that slid may be still by the time the pointer enters it; elsewhere
/// the pointer leaves a region and enters the next on the same frame, and the
/// region is seen sliding on from there.
class _Region {
  _Region(this._context);

  final BuildContext _context;

  /// [origin] when the pointer last left any region.
  Offset? originAtLastExit;

  Offset? get origin {
    final box = _context.mounted ? _context.findRenderObject() : null;
    return box is RenderBox && box.attached && box.hasSize
        ? box.localToGlobal(Offset.zero)
        : null;
  }
}
