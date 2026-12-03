import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/settings/provider/state/wheel_scroll_factor_setting.dart';
import 'package:shell/shared/util/reorder_drag.dart';
import 'package:shell/shared/widget/scroll_stepper.dart';

void main() {
  late List<int> steps;

  Future<void> pump(
    WidgetTester tester, {
    double factor = 1,
    Axis? axis,
    Widget? child,
  }) {
    steps = [];
    return tester.pumpWidget(
      ProviderScope(
        overrides: [wheelScrollFactorSettingProvider.overrideWithValue(factor)],
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ScrollStepper(
            axis: axis,
            onStep: steps.add,
            child: child ?? const SizedBox.expand(),
          ),
        ),
      ),
    );
  }

  Future<void> wheel(WidgetTester tester, Offset delta) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse)
      ..hover(const Offset(100, 100));
    await tester.sendEventToBinding(pointer.scroll(delta));
  }

  testWidgets('a wheel notch is one step on either axis', (tester) async {
    await pump(tester);
    await wheel(tester, const Offset(0, 53));
    await wheel(tester, const Offset(0, -53));
    await wheel(tester, const Offset(53, 0));
    expect(steps, [1, -1, 1]);
  });

  testWidgets('the wheel speed does not change the steps', (tester) async {
    await pump(tester, factor: 3);
    await wheel(tester, const Offset(0, 53 * 3));
    expect(steps, [1]);

    await pump(tester, factor: 0.5);
    await wheel(tester, const Offset(0, 53 / 2));
    expect(steps, [1]);
  });

  testWidgets('a high-resolution wheel steps once per notch', (tester) async {
    await pump(tester);
    for (var i = 0; i < 7; i++) {
      await wheel(tester, const Offset(0, 53 / 8));
    }
    expect(steps, isEmpty);
    await wheel(tester, const Offset(0, 53 / 8));
    expect(steps, [1]);
  });

  testWidgets('turning back drops the partial step', (tester) async {
    await pump(tester);
    await wheel(tester, const Offset(0, 40));
    await wheel(tester, const Offset(0, -53));
    expect(steps, [-1]);
  });

  testWidgets('a touchpad steps by distance, opposite to its pan', (
    tester,
  ) async {
    await pump(tester);
    final gesture = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    await gesture.panZoomStart(const Offset(100, 100));
    await gesture.panZoomUpdate(
      const Offset(100, 100),
      pan: const Offset(0, -50),
    );
    expect(steps, isEmpty);
    await gesture.panZoomUpdate(
      const Offset(100, 100),
      pan: const Offset(0, -170),
    );
    expect(steps, [1, 1]);
    await gesture.panZoomEnd();
  });

  testWidgets('an axis steps alone and leaves the other wheel behind', (
    tester,
  ) async {
    await pump(tester, axis: Axis.horizontal);
    var behind = 0;
    final pointer = TestPointer(1, PointerDeviceKind.mouse)
      ..hover(const Offset(100, 100));
    Future<void> wheelOver(Offset delta) =>
        tester.sendEventToBinding(pointer.scroll(delta));
    // What scrolls behind, such as the list around a slider, gets the
    // wheel the stepper does not claim.
    void scrollBehind(PointerEvent event) {
      if (event is PointerScrollEvent) {
        GestureBinding.instance.pointerSignalResolver.register(
          event,
          (_) => behind++,
        );
      }
    }

    GestureBinding.instance.pointerRouter.addGlobalRoute(scrollBehind);
    addTearDown(
      () =>
          GestureBinding.instance.pointerRouter.removeGlobalRoute(scrollBehind),
    );
    await wheelOver(const Offset(0, 53));
    expect(steps, isEmpty);
    expect(behind, 1);
    await wheelOver(const Offset(-53, 0));
    expect(steps, [-1]);
    expect(behind, 1);
  });

  testWidgets('a touchpad steps along the axis only', (tester) async {
    await pump(tester, axis: Axis.horizontal);
    final gesture = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    await gesture.panZoomStart(const Offset(100, 100));
    await gesture.panZoomUpdate(
      const Offset(100, 100),
      pan: const Offset(0, -170),
    );
    expect(steps, isEmpty);
    await gesture.panZoomUpdate(
      const Offset(100, 100),
      pan: const Offset(85, -170),
    );
    expect(steps, [-1]);
    await gesture.panZoomEnd();
  });

  testWidgets('a widget inside keeps the wheel it answers', (tester) async {
    await pump(
      tester,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: (event) => GestureBinding
            .instance
            .pointerSignalResolver
            .register(event, (_) {}),
      ),
    );
    await wheel(tester, const Offset(0, 53));
    expect(steps, isEmpty);
  });

  testWidgets('nothing steps while a panel item is dragged', (tester) async {
    await pump(tester);
    ReorderDragController.instance.begin();
    addTearDown(ReorderDragController.instance.end);
    await wheel(tester, const Offset(0, 53));
    expect(steps, isEmpty);
  });
}
