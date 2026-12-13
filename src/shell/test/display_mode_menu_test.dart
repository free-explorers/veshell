import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/window/model/persistent_window.serializable.dart';
import 'package:shell/window/widget/display_mode_menu.dart';

void main() {
  testWidgets('the tab button opens the modes, and picks another', (
    tester,
  ) async {
    final picked = <DisplayMode>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: DisplayModeMenuButton(
              selectedMode: DisplayMode.maximized,
              onSelected: picked.add,
            ),
          ),
        ),
      ),
    );

    // Closed, it says the mode it is in.
    expect(find.byTooltip('Maximized'), findsOneWidget);
    expect(find.byType(MenuItemButton), findsNothing);

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();
    expect(
      find.byType(MenuItemButton),
      findsNWidgets(DisplayMode.values.length),
    );
    // The mode it is in is not picked again.
    final current = tester.widget<MenuItemButton>(
      find.widgetWithText(MenuItemButton, 'Maximized'),
    );
    expect(current.onPressed, isNull);

    await tester.tap(find.widgetWithText(MenuItemButton, 'Game'));
    await tester.pumpAndSettle();
    expect(picked, [DisplayMode.game]);
    expect(find.byType(MenuItemButton), findsNothing);
  });
}
