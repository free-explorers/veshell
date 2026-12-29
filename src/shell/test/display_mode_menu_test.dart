import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/widget/display_mode_menu.dart';

void main() {
  testWidgets('the menu picks another mode, and whether the tile stays', (
    tester,
  ) async {
    final picked = <DisplayMode>[];
    final persistent = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                ...displayModeMenuItems(
                  context,
                  selectedMode: DisplayMode.maximized,
                  onSelected: picked.add,
                ),
                PersistentMenuItem(persistent: true, onChanged: persistent.add),
              ],
            ),
          ),
        ),
      ),
    );

    // The mode it is in is not picked again.
    final current = tester.widget<MenuItemButton>(
      find.widgetWithText(MenuItemButton, 'Maximized'),
    );
    expect(current.onPressed, isNull);

    await tester.tap(find.widgetWithText(MenuItemButton, 'Game'));
    await tester.pumpAndSettle();
    expect(picked, [DisplayMode.game]);

    await tester.tap(find.widgetWithText(MenuItemButton, 'Persistent'));
    await tester.pumpAndSettle();
    expect(persistent, [false]);
  });
}
