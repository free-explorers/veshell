import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/platform/model/event/meta_popup_created/meta_popup_created.serializable.dart';
import 'package:shell/meta_window/provider/meta_popup_for_id.dart';
import 'package:shell/meta_window/provider/meta_popup_state.dart';
import 'package:shell/platform/model/event/meta_popup_patches/meta_popup_patches.serializable.dart';
import 'package:shell/screen/util/keyboard_hold.dart';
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
        child: TilesFollowMouse(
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
                      child: FollowedTile(
                        enabled: true,
                        onFocus: () => focused.add(name),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  Positioned.fill(
                    child: ValueListenableBuilder(
                      valueListenable: covered,
                      builder: (context, covered, _) => covered
                          ? const CoversFollowedTiles(
                              child: MouseRegion(child: SizedBox.expand()),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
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

  /// Puts [mouse] at [position], which it was not over before.
  Future<void> appear(TestGesture mouse, Offset position) async {
    await mouse.addPointer(location: position);
    await mouse.moveTo(position + const Offset(1, 0));
  }

  testWidgets('the focus follows the pointer from tile to tile', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await appear(mouse, inA);
    await mouse.moveTo(inB);
    await mouse.moveTo(inA);
    expect(focused, ['b', 'a']);
  });

  testWidgets('motion within a tile leaves the focus alone', (tester) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await appear(mouse, inA);
    await mouse.moveTo(inA + const Offset(20, 0));
    await mouse.moveTo(inA + const Offset(40, 10));
    expect(focused, isEmpty);
  });

  for (final step in [50.0, 400.0]) {
    testWidgets('a tile that slid under the pointer by $step px a frame is '
        'focused once crossed into', (tester) async {
      final (focused, shift, mouse) = await pumpTiles(tester);

      await appear(mouse, inA);
      while (shift.value < 400) {
        shift.value += step;
        await tester.pump();
        await mouse.moveBy(const Offset(1, 0));
      }
      expect(focused, isEmpty, reason: 'b came to the pointer');

      shift.value = 0;
      await tester.pump();
      await mouse.moveTo(inB);
      expect(focused, ['b']);
    });
  }

  testWidgets('a tile reached while covered is focused once uncovered', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await appear(mouse, inA);
    covered.value = true;
    await tester.pump();
    await mouse.moveTo(inB);
    covered.value = false;
    await tester.pump();
    expect(focused, isEmpty, reason: 'the pointer is still');
    await mouse.moveTo(inB + const Offset(5, 0));
    expect(focused, ['b']);
  });

  testWidgets('a tile chosen while covered keeps the focus', (tester) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await appear(mouse, inA);
    covered.value = true;
    await tester.pump();
    await mouse.moveTo(inB);
    TilesFollowMouse.settle();
    covered.value = false;
    await tester.pump();
    await mouse.moveTo(inB + const Offset(5, 0));
    expect(focused, isEmpty);
  });

  testWidgets('a tile only uncovered takes no focus', (tester) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await appear(mouse, inA);
    covered.value = true;
    await tester.pump();
    await mouse.moveTo(inA + const Offset(5, 0));
    covered.value = false;
    await tester.pump();
    await mouse.moveTo(inA + const Offset(10, 0));
    expect(focused, isEmpty);
  });

  testWidgets('a drag keeps the focus until the button is released', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await appear(mouse, inA);
    await mouse.down(inA);
    await mouse.moveTo(inB);
    await mouse.up();
    expect(focused, isEmpty);
    await mouse.moveTo(inB + const Offset(5, 0));
    await mouse.moveTo(inB + const Offset(10, 0));
    expect(focused, ['b']);
  });

  testWidgets('a crossing counts while the row takes no pointer', (
    tester,
  ) async {
    final focused = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [focusFollowsMouseSettingProvider.overrideWithValue(true)],
        child: TilesFollowMouse(
          child: IgnorePointer(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Row(
                children: [
                  for (final name in ['a', 'b'])
                    Expanded(
                      child: FollowedTile(
                        enabled: true,
                        onFocus: () => focused.add(name),
                        child: const SizedBox.expand(),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await appear(mouse, inA);
    await mouse.moveTo(inB);
    expect(focused, ['b']);
  });

  testWidgets('a drag released in its tile leaves nothing behind', (
    tester,
  ) async {
    final (focused, shift, mouse) = await pumpTiles(tester);

    await appear(mouse, inA);
    await mouse.down(inA);
    await mouse.moveTo(inA + const Offset(50, 0));
    await mouse.up();
    covered.value = true;
    await tester.pump();
    covered.value = false;
    await tester.pump();
    await mouse.moveBy(const Offset(1, 0));
    shift.value = 400;
    await tester.pump();
    await mouse.moveBy(const Offset(1, 0));
    expect(focused, isEmpty);
  });

  testWidgets('a drag out of the view counts from where it began', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester);

    await appear(mouse, inA);
    await mouse.down(inA);
    await mouse.moveTo(const Offset(900, 300));
    await mouse.up();
    await mouse.moveTo(inB);
    expect(focused, ['b']);
  });

  testWidgets('another device moves the same pointer', (tester) async {
    final (focused, _, _) = await pumpTiles(tester);
    final first = TestPointer(1, PointerDeviceKind.mouse, 11);
    final second = TestPointer(2, PointerDeviceKind.mouse, 12);

    await tester.sendEventToBinding(first.addPointer(location: inA));
    await tester.sendEventToBinding(first.hover(inA));
    await tester.sendEventToBinding(second.addPointer(location: inA));
    await tester.sendEventToBinding(second.hover(inA + const Offset(1, 0)));
    expect(focused, isEmpty);

    await tester.sendEventToBinding(second.hover(inB));
    expect(focused, ['b']);
    await tester.sendEventToBinding(first.hover(inB + const Offset(1, 0)));
    expect(focused, ['b']);
    await tester.sendEventToBinding(first.hover(inA));
    expect(focused, ['b', 'a']);
  });

  testWidgets('nothing follows the pointer when the setting is off', (
    tester,
  ) async {
    final (focused, _, mouse) = await pumpTiles(tester, enabled: false);

    await appear(mouse, inA);
    await mouse.moveTo(inB);
    expect(focused, isEmpty);
  });

  group('the keyboard is held', () {
    Future<(List<String>, TestGesture, BuildContext)> pumpHolder(
      WidgetTester tester,
      Widget Function(Widget child) holder,
    ) async {
      final focused = <String>[];
      final container = ProviderContainer(
        overrides: [focusFollowsMouseSettingProvider.overrideWithValue(true)],
      );
      addTearDown(container.dispose);
      late BuildContext inner;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            builder: (context, child) => Row(
              children: [
                Expanded(child: child!),
                Expanded(
                  child: FocusFollowsMouse(
                    onFocus: () => focused.add('other'),
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
            home: holder(
              Focus(
                autofocus: true,
                child: Builder(
                  builder: (context) {
                    inner = context;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await appear(mouse, inA);
      return (focused, mouse, inner);
    }

    testWidgets('by a dialog, until it closes', (tester) async {
      final (focused, mouse, context) = await pumpHolder(tester, (c) => c);
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) =>
              const Material(child: Focus(autofocus: true, child: SizedBox())),
        ),
      );
      await tester.pumpAndSettle();
      await mouse.moveTo(inB);
      expect(focused, isEmpty);

      await mouse.moveTo(inA);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      await mouse.moveTo(inB);
      expect(focused, ['other']);
    });

    testWidgets('by a prompt', (tester) async {
      final (focused, mouse, _) = await pumpHolder(
        tester,
        (child) => KeyboardPrompt(child: child),
      );
      await mouse.moveTo(inB);
      expect(focused, isEmpty);
    });

    testWidgets("by a menu of the keyboard's window, until it closes", (
      tester,
    ) async {
      final (focused, mouse, context) = await pumpHolder(
        tester,
        (child) => TilePopupOwner(metaWindowIds: const ['w'], child: child),
      );
      final container = ProviderScope.containerOf(context, listen: false);
      final popup = container.read(metaPopupStateProvider('p').notifier)
        ..create(
          MetaPopupCreatedMessage(
            id: 'p',
            parent: 'w',
            surfaceId: 1,
            scaleRatio: 1,
            position: Offset.zero,
          ),
        );
      await mouse.moveTo(inB);
      expect(focused, ['other'], reason: 'a popup without grab, as a tooltip');

      await mouse.moveTo(inA);
      await popup.patch(
        const MetaPopupPatchMessage.updateGrabbed(id: 'p', value: true),
        propagate: false,
      );
      await mouse.moveTo(inB);
      expect(focused, ['other']);

      await mouse.moveTo(inA);
      container.read(metaPopupForIdProvider('w').notifier).remove('p');
      await mouse.moveTo(inB);
      expect(focused, ['other', 'other']);
    });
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
