import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/screen/widget/focus_follows_mouse.dart';
import 'package:shell/settings/provider/state/focus_follows_mouse_setting.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';

void main() {
  /// Whether something opaque covers the tiles.
  final covered = ValueNotifier(false);

  /// Pumps two tiles, `a` and `b`, side by side in an 800x600 view; the row
  /// is shifted left by `shift`.
  Future<(List<String>, ValueNotifier<double>, TestGesture)> pumpTiles(
    WidgetTester tester, {
    bool enabled = true,
  }) async {
    final focused = <String>[];
    covered.value = false;
    final shift = ValueNotifier<double>(0);
    addTearDown(shift.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          focusFollowsMouseSettingProvider.overrideWithValue(enabled),
        ],
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ValueListenableBuilder(
            valueListenable: shift,
            builder: (context, value, _) => Stack(
              children: [
                for (final (index, name) in ['a', 'b'].indexed)
                  Positioned(
                    left: index * 400 - value,
                    top: 0,
                    width: 400,
                    height: 600,
                    child: FocusFollowsMouse(
                      onFocus: () => focused.add(name),
                      child: const SizedBox.expand(),
                    ),
                  ),
                Positioned.fill(
                  child: ValueListenableBuilder(
                    valueListenable: covered,
                    builder: (context, covered, _) => covered
                        ? const MouseRegion(child: SizedBox.expand())
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    return (focused, shift, mouse);
  }

  const inA = Offset(200, 300);
  const inB = Offset(600, 300);

  testWidgets('the focus follows the pointer from tile to tile', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await mouse.addPointer(location: inA);
    await mouse.moveTo(inB);
    await mouse.moveTo(inA);
    expect(focused, ['a', 'b', 'a']);
  });

  testWidgets('motion within a tile leaves the focus alone', (tester) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await mouse.addPointer(location: inA);
    await mouse.moveTo(inA + const Offset(20, 0));
    await mouse.moveTo(inA + const Offset(40, 10));
    expect(focused, ['a']);
  });

  /// Slides the row to [to] in steps of 100 px, one per frame, calling
  /// [onFrame] after each.
  Future<void> slide(
    WidgetTester tester,
    ValueNotifier<double> shift,
    double to, {
    Future<void> Function()? onFrame,
  }) async {
    while (shift.value != to) {
      shift.value += 100;
      await tester.pump();
      await onFrame?.call();
    }
    await tester.pump();
    await tester.pump();
  }

  testWidgets('a tile that slid under the pointer is focused on motion', (
    tester,
  ) async {
    final (focused, shift, mouse) = await pumpTiles(tester);

    await mouse.addPointer(location: const Offset(150, 300));
    await slide(tester, shift, 400);
    expect(focused, ['a'], reason: 'the pointer is still');

    await mouse.moveTo(const Offset(155, 300));
    expect(focused, ['a', 'b']);
    await mouse.moveTo(const Offset(160, 300));
    expect(focused, ['a', 'b']);
  });

  testWidgets('a tile that stopped before the pointer entered it is focused on '
      'motion', (tester) async {
    final (focused, shift, mouse) = await pumpTiles(tester);

    // As a scrolling row does, the tiles let no pointer in while they slide.
    await mouse.addPointer(location: inA);
    covered.value = true;
    await tester.pump();
    await tester.pump();
    shift.value = 400;
    await tester.pump();
    covered.value = false;
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(focused, ['a']);

    await mouse.moveTo(inA + const Offset(5, 0));
    expect(focused, ['a', 'b']);
  });

  testWidgets('motion during a slide focuses no tile passing by', (
    tester,
  ) async {
    final (focused, shift, mouse) = await pumpTiles(tester);

    await mouse.addPointer(location: const Offset(150, 300));
    var x = 150.0;
    // b comes under the pointer and leaves it.
    await slide(
      tester,
      shift,
      800,
      onFrame: () => mouse.moveTo(Offset(x += 1, 300)),
    );
    await mouse.moveTo(Offset(x + 1, 300));
    expect(focused, ['a']);
  });

  testWidgets('a tile only uncovered takes no focus on motion', (tester) async {
    final (focused, shift, mouse) = await pumpTiles(tester);

    await mouse.addPointer(location: inA);
    covered.value = true;
    await tester.pump();
    await tester.pump();
    covered.value = false;
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await mouse.moveTo(inA + const Offset(5, 0));
    expect(focused, ['a']);
    expect(shift.value, 0);
  });

  testWidgets('a drag keeps the focus until the button is released', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await mouse.addPointer(location: inA);
    await mouse.down(inA);
    await mouse.moveTo(inB);
    expect(focused, ['a']);

    await mouse.up();
    await mouse.moveTo(inB + const Offset(5, 0));
    expect(focused, ['a', 'b']);
    await mouse.moveTo(inB + const Offset(10, 0));
    expect(focused, ['a', 'b']);
  });

  testWidgets('a drag that comes back to its tile moves no focus', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await mouse.addPointer(location: inA);
    await mouse.down(inA);
    await mouse.moveTo(inB);
    await mouse.moveTo(inA);
    await mouse.up();
    await mouse.moveTo(inA + const Offset(5, 0));
    expect(focused.where((name) => name == 'b'), isEmpty);
  });

  testWidgets('nothing follows the pointer when the setting is off', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester, enabled: false);

    await mouse.addPointer(location: inA);
    await mouse.moveTo(inB);
    expect(focused, isEmpty);
  });

  test('the setting is off unless it is true', () {
    for (final (value, expected) in [
      (null, false),
      (false, false),
      ('true', false),
      (true, true),
    ]) {
      final container = ProviderContainer(
        overrides: [
          jsonValueByPathProvider(
            focusFollowsMousePath,
          ).overrideWithValue(value),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(focusFollowsMouseSettingProvider), expected);
    }
  });
}
