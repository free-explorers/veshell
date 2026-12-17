import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/form/form_actions.dart';
import 'package:shell/shared/widget/form/password_field.dart';
import 'package:shell/shared/widget/form/search_field.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: Column(children: [child])),
  ),
);

void main() {
  testWidgets('a search field is a pill, cleared by its button', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final changes = <String>[];
    await _pump(
      tester,
      SearchField(controller: controller, onChanged: changes.add),
    );

    final decoration = tester
        .widget<TextField>(find.byType(TextField))
        .decoration!;
    expect(decoration.hintText, 'Search');
    expect(decoration.filled, isTrue);
    expect(tester.getSize(find.byType(TextField)).height, 48);
    expect(find.byTooltip('Clear search'), findsNothing);

    await tester.enterText(find.byType(TextField), 'term');
    await tester.pump();
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump();
    expect(controller.text, isEmpty);
    expect(changes, ['term', '']);
    expect(find.byTooltip('Clear search'), findsNothing);
  });

  testWidgets('a search field cleared its own way', (tester) async {
    final controller = TextEditingController(text: 'term');
    addTearDown(controller.dispose);
    var cleared = 0;
    await _pump(
      tester,
      SearchField(controller: controller, onClear: () => cleared++),
    );
    await tester.tap(find.byTooltip('Clear search'));
    expect(cleared, 1);
    expect(controller.text, 'term');
  });

  testWidgets('a large search field is taller', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await _pump(
      tester,
      SearchField(controller: controller, size: SearchFieldSize.large),
    );
    expect(tester.getSize(find.byType(TextField)).height, 56);
  });

  testWidgets('a password is hidden until shown, its actions before the eye', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'secret');
    addTearDown(controller.dispose);
    await _pump(
      tester,
      PasswordField(
        controller: controller,
        labelText: 'Password',
        actions: [
          IconButton(
            tooltip: 'Generate',
            onPressed: () {},
            icon: const Icon(Icons.casino),
          ),
        ],
      ),
    );

    bool obscured() =>
        tester.widget<TextField>(find.byType(TextField)).obscureText;
    expect(obscured(), isTrue);
    expect(
      tester.getCenter(find.byTooltip('Generate')).dx,
      lessThan(tester.getCenter(find.byTooltip('Show password')).dx),
    );

    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    expect(obscured(), isFalse);
    expect(find.byTooltip('Hide password'), findsOneWidget);
  });

  testWidgets('Tab goes from a password to the next field, past the eye', (
    tester,
  ) async {
    final password = TextEditingController();
    final next = TextEditingController();
    addTearDown(password.dispose);
    addTearDown(next.dispose);
    await _pump(
      tester,
      Column(
        children: [
          PasswordField(controller: password, autofocus: true),
          TextField(controller: next),
        ],
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final focused = tester.widget<EditableText>(find.byType(EditableText).last);
    expect(focused.focusNode.hasFocus, isTrue);
  });

  testWidgets('password fields sharing a notifier show together', (
    tester,
  ) async {
    final first = TextEditingController();
    final second = TextEditingController();
    final isObscured = ValueNotifier(true);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    addTearDown(isObscured.dispose);
    await _pump(
      tester,
      Column(
        children: [
          PasswordField(controller: first, isObscured: isObscured),
          PasswordField(controller: second, isObscured: isObscured),
        ],
      ),
    );

    await tester.tap(find.byTooltip('Show password').first);
    await tester.pump();
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    expect(fields.map((field) => field.obscureText), [false, false]);
  });

  testWidgets('the main action is filled and last, a spinner while busy', (
    tester,
  ) async {
    var saved = 0;
    Widget actions({required bool isBusy}) => FormActions(
      label: 'Save',
      onPressed: () => saved++,
      isBusy: isBusy,
      secondary: [TextButton(onPressed: () {}, child: const Text('Cancel'))],
    );

    await _pump(tester, actions(isBusy: false));
    expect(
      tester.getCenter(find.text('Cancel')).dx,
      lessThan(tester.getCenter(find.text('Save')).dx),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    expect(saved, 1);

    await _pump(tester, actions(isBusy: true));
    expect(find.text('Save'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
  });
}
