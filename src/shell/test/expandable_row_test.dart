import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/expandable_row.dart';

Widget _card() => MaterialApp(
  theme: ThemeData(brightness: Brightness.dark),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: 400,
        child: Card(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('Title')),
              ExpandableRow(
                builder: (context, {required isExpanded}) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      title: const Text('Row'),
                      onTap: ExpandableContainer.of(context).toggle,
                    ),
                    if (isExpanded) const Flexible(child: Text('List')),
                  ],
                ),
              ),
              const ListTile(title: Text('Sibling')),
            ],
          ),
        ),
      ),
    ),
  ),
);

/// The [Card] that holds [finder]'s widget, nearest first.
Card _cardOf(WidgetTester tester, Finder finder) => tester.widget<Card>(
  find.ancestor(of: finder, matching: find.byType(Card)).first,
);

void main() {
  testWidgets('opens the row alone, its card staying where it is', (
    tester,
  ) async {
    await tester.pumpWidget(_card());
    expect(find.text('List'), findsNothing);
    // Closed, the row is part of its card.
    expect(_cardOf(tester, find.text('Row')).color, Colors.transparent);

    await tester.tap(find.text('Row'));
    await tester.pumpAndSettle();

    expect(find.text('List'), findsOneWidget);
    // The title and the sibling are not carried into the opened card.
    expect(find.text('Title'), findsOneWidget);
    expect(find.text('Sibling'), findsOneWidget);
    expect(
      find.ancestor(of: find.text('List'), matching: find.text('Title')),
      findsNothing,
    );
  });

  testWidgets('the opened row is a raised card on the card tone', (
    tester,
  ) async {
    await tester.pumpWidget(_card());
    await tester.tap(find.text('Row'));
    await tester.pumpAndSettle();

    final scheme = ThemeData(brightness: Brightness.dark).colorScheme;
    final opened = _cardOf(tester, find.text('List'));
    expect(opened.color, scheme.surfaceContainerLow);
    expect(opened.elevation, greaterThan(0));
  });

  testWidgets('closes on a tap of its row, or outside it', (tester) async {
    await tester.pumpWidget(_card());
    await tester.tap(find.text('Row'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Row').last);
    await tester.pumpAndSettle();
    expect(find.text('List'), findsNothing);

    await tester.tap(find.text('Row'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 590));
    await tester.pumpAndSettle();
    expect(find.text('List'), findsNothing);
  });
}
