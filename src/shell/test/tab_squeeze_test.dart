import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shell/workspace/widget/tab_squeeze.dart';

List<TabWidths> _tabs(List<double> widths) => [
  for (final width in widths) (natural: width, minimum: 0),
];

void main() {
  test('tabs that fit keep their width', () {
    expect(squeezedTabWidth([], 100), double.infinity);
    expect(squeezedTabWidth(_tabs([300, 200, 48]), 548), double.infinity);
  });

  test('the widest tabs are squeezed first', () {
    // The 48 and 160 tabs are left alone; the others share the rest.
    expect(squeezedTabWidth(_tabs([300, 48, 160, 320]), 648), 220);
  });

  test('tabs are not squeezed below the minimum', () {
    expect(
      squeezedTabWidth(_tabs(List.filled(10, 300)), 600),
      minSqueezedTabWidth,
    );
  });

  test('squeezed tabs never exceed the room', () {
    final width = squeezedTabWidth(_tabs([300, 300, 300]), 700);
    expect(width * 3, lessThanOrEqualTo(700));
  });

  test(
    'a tab keeps the width its content needs, the others make up for it',
    () {
      const controls = (natural: 300.0, minimum: 224.0);
      // (600 - 224) / 2
      expect(
        squeezedTabWidth([
          controls,
          ..._tabs([300, 300]),
        ], 600),
        188,
      );
      // Wide enough for the controls: shared as if they were not there.
      expect(
        squeezedTabWidth([
          controls,
          ..._tabs([300, 300]),
        ], 750),
        250,
      );
      // Alone in less than it needs, it is still limited.
      expect(squeezedTabWidth([controls], 200), 200);
    },
  );

  testWidgets('tabs closed under the pointer leave the others their width', (
    tester,
  ) async {
    final scrollController = ScrollController();
    final layout = TabRowLayout(
      vsync: tester,
      scrollController: scrollController,
    );
    addTearDown(layout.dispose);
    addTearDown(scrollController.dispose);

    Future<void> show(List<Object> keys) async {
      layout.configure(keys: keys, selectedIndex: 0, width: 800);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            controller: scrollController,
            child: Row(
              children: [
                for (final key in keys)
                  SqueezableTab(
                    key: ValueKey(key),
                    layout: layout,
                    tabKey: key,
                    // 300 wide, squeezed down to 100.
                    child: const Wrap(
                      children: [
                        SizedBox(width: 100, height: 10),
                        SizedBox(width: 100, height: 10),
                        SizedBox(width: 100, height: 10),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    double widthOf(Object key) =>
        tester.getSize(find.byKey(ValueKey(key))).width;

    await show(['a', 'b', 'c', 'd']);
    expect(widthOf('a'), 200);

    layout.setHovered(value: true);
    await show(['a', 'b', 'c']);
    expect(widthOf('a'), 200);
    await show(['a', 'c']);
    expect(widthOf('c'), 200);

    layout.setHovered(value: false);
    await tester.pumpAndSettle();
    expect(widthOf('a'), 300);

    // A tab added shares the room again, wherever the pointer is.
    await show(['a', 'b', 'c', 'd']);
    layout.setHovered(value: true);
    await show(['a', 'b', 'c']);
    expect(widthOf('a'), 200);
    await show(['a', 'b', 'e']);
    expect(widthOf('a'), 266);
  });
}
