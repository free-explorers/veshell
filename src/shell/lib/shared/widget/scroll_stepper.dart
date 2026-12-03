import 'package:flutter/gestures.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/settings/provider/state/wheel_scroll_factor_setting.dart';
import 'package:shell/shared/util/reorder_drag.dart';

/// The logical pixels of one wheel notch before the wheel scroll factor: the
/// compositor's `DEFAULT_WHEEL_SCROLL_PIXELS_PER_DETENT`.
const wheelPixelsPerNotch = 53.0;

/// How far two fingers travel on a touchpad for one step.
const touchpadPixelsPerStep = 80.0;

/// The [ScrollStepper] answering each touchpad scroll, by pointer.
final _panOwners = <int, Object>{};

/// Turns scrolling over [child] into steps: 1 down or right, -1 up or left.
///
/// A wheel notch is one step, whatever the configured wheel speed and however
/// many events a high-resolution wheel splits it into.
///
/// Nested, only the innermost under the pointer steps.
class ScrollStepper extends HookConsumerWidget {
  const ScrollStepper({
    required this.onStep,
    required this.child,
    this.axis,
    super.key,
  });

  final void Function(int direction) onStep;
  final Widget child;

  /// The only axis that steps, when set. A wheel turned along the other one
  /// is left to whatever scrolls behind, such as the list [child] is in.
  final Axis? axis;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The part of a step scrolled so far.
    final remainder = useRef<double>(0);
    final token = useMemoized(Object.new);

    double distanceOf(Offset delta) => switch (axis) {
      Axis.horizontal => delta.dx,
      Axis.vertical => delta.dy,
      null => delta.dx.abs() > delta.dy.abs() ? delta.dx : delta.dy,
    };

    void scroll(Offset delta, double pixelsPerStep) {
      final distance = distanceOf(delta);
      if (distance == 0 || pixelsPerStep <= 0) return;
      // A panel being reordered must not change under the dragged item.
      if (ReorderDragController.instance.isDragging.value) return;
      // Turning back starts a new step rather than undoing the partial one.
      if (distance.sign != remainder.value.sign) remainder.value = 0;
      remainder.value += distance / pixelsPerStep;
      // The scale round trip leaves a notch a hair short of a whole step.
      final steps = (remainder.value + 0.01 * distance.sign).truncate();
      remainder.value -= steps;
      for (var i = 0; i < steps.abs(); i++) {
        onStep(steps.sign);
      }
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: (event) {
        if (event is! PointerScrollEvent) return;
        if (distanceOf(event.scrollDelta) == 0) return;
        // Only one widget answers a wheel: the innermost, such as a tray icon.
        GestureBinding.instance.pointerSignalResolver.register(event, (_) {
          scroll(
            event.scrollDelta,
            wheelPixelsPerNotch * ref.read(wheelScrollFactorSettingProvider),
          );
        });
      },
      onPointerPanZoomStart: (event) {
        remainder.value = 0;
        // The innermost listener gets the event first.
        _panOwners.putIfAbsent(event.pointer, () => token);
      },
      onPointerPanZoomUpdate: (event) {
        if (_panOwners[event.pointer] != token) return;
        // The pan follows the content, which moves opposite to the scroll.
        scroll(-event.localPanDelta, touchpadPixelsPerStep);
      },
      onPointerPanZoomEnd: (event) => _panOwners.remove(event.pointer),
      child: child,
    );
  }
}
