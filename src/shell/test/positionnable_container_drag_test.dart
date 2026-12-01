import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/widget/container_with_positionnable_children/container_with_positionnable_children.dart';

void main() {
  late DragUpdateController updates;
  late DragEndController ends;

  Future<void> pumpContainer(WidgetTester tester) => tester.pumpWidget(
    ProviderScope(
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: ContainerWithPositionnableChildren(
          children: [
            Builder(
              builder: (context) {
                final widget = RepositionnableControllerWidget.of(context);
                updates = widget.dragUpdateController;
                ends = widget.dragEndController;
                return const SizedBox.expand();
              },
            ),
          ],
        ),
      ),
    ),
  );

  testWidgets('only the first finger down drags', (tester) async {
    await pumpContainer(tester);
    var moved = Offset.zero;
    updates.addListener(() => moved += updates.value.delta);
    var ended = 0;
    ends.addListener(() => ended++);

    final first = await tester.startGesture(const Offset(100, 100), pointer: 1);
    final second = await tester.startGesture(
      const Offset(300, 300),
      pointer: 2,
    );
    await first.moveBy(const Offset(10, 0));
    await second.moveBy(const Offset(50, 50));
    expect(moved, const Offset(10, 0));

    await second.up();
    expect(ended, 0);
    await first.up();
    expect(ended, 1);
  });

  testWidgets('a cancelled touch ends its drag', (tester) async {
    await pumpContainer(tester);
    var ended = 0;
    ends.addListener(() => ended++);

    final first = await tester.startGesture(const Offset(100, 100), pointer: 1);
    await first.cancel();
    expect(ended, 1);

    // The next one drags again.
    var moves = 0;
    updates.addListener(() => moves++);
    final next = await tester.startGesture(const Offset(100, 100), pointer: 2);
    await next.moveBy(const Offset(10, 0));
    expect(moves, 1);
    await next.up();
    expect(ended, 2);
  });
}
