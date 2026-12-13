import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/window/widget/placeholder_card_content.dart';
import 'package:shell/window/widget/window_placeholder.dart';

void main() {
  testWidgets('a click outside the field keeps the edited command', (
    tester,
  ) async {
    String? saved;
    var calls = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                ExecCommandEditor(
                  maxWidth: 400,
                  originalExec: 'zotero -url %U',
                  onChanged: (exec) {
                    saved = exec;
                    calls++;
                  },
                ),
                const SizedBox(key: Key('outside'), width: 200, height: 200),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(PlaceholderInput));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'zotero');
    await tester.tap(find.byKey(const Key('outside')));
    await tester.pump();

    expect(saved, 'zotero');
    expect(calls, 1);

    // Once saved, a further click outside does not submit again.
    await tester.tap(find.byKey(const Key('outside')));
    await tester.pump();
    expect(calls, 1);
  });

  testWidgets('a refused text keeps the field open, with the keyboard', (
    tester,
  ) async {
    final submitted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlaceholderInput(
            text: '~',
            icon: Icons.folder,
            maxWidth: 400,
            onSubmitted: (text) {
              submitted.add(text);
              return text == '/tmp';
            },
          ),
        ),
      ),
    );

    await tester.tap(find.byType(PlaceholderInput));
    await tester.pump();
    await tester.pump();
    // It has the keyboard, outlined in the primary color.
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
    final shape =
        tester
                .widget<Material>(
                  find
                      .descendant(
                        of: find.byType(PlaceholderInput),
                        matching: find.byType(Material),
                      )
                      .first,
                )
                .shape!
            as StadiumBorder;
    expect(shape.side.style, BorderStyle.solid);
    await tester.enterText(find.byType(TextField), '/nope');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(submitted, ['/nope']);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);

    await tester.enterText(find.byType(TextField), '/tmp');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(submitted, ['/nope', '/tmp']);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('~'), findsOneWidget);
  });

  testWidgets('Escape gives the text back', (tester) async {
    final submitted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlaceholderInput(
            text: 'https://example.org/',
            icon: Icons.public,
            maxWidth: 400,
            submitsOnTapOutside: false,
            onSubmitted: (text) {
              submitted.add(text);
              return true;
            },
          ),
        ),
      ),
    );

    await tester.tap(find.byType(PlaceholderInput));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'other');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(submitted, isEmpty);
    expect(find.text('https://example.org/'), findsOneWidget);
  });

  testWidgets('the check takes the text and closes the field for good', (
    tester,
  ) async {
    final submitted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: PlaceholderInput(
              text: '~',
              maxWidth: 400,
              onSubmitted: (text) {
                submitted.add(text);
                return true;
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(PlaceholderInput));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '/tmp');
    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();

    expect(submitted, ['/tmp']);
    expect(find.byType(TextField), findsNothing);
  });
}
