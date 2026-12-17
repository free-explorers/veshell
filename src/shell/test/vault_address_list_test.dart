import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_drawer_desktop_entries.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/vault/widget/vault_address_list.dart';

LocalizedDesktopEntry _application(String id, String name) =>
    LocalizedDesktopEntry(
      desktopEntry: DesktopEntry(entries: const {}, id: id),
      entries: {DesktopEntryKey.name.string: name},
    );

final List<LocalizedDesktopEntry> _installed = [
  _application('org.gnome.Fractal', 'Fractal'),
  _application('alpha', 'Alpha'),
  // Named as its site is.
  _application('im.riot.Riot', 'Matrix.org'),
];

void main() {
  test('a site is typed with or without its scheme, never as a word', () {
    expect(vaultSiteAddress('example.org'), 'https://example.org');
    expect(
      vaultSiteAddress(' http://localhost:8080 '),
      'http://localhost:8080',
    );
    expect(
      vaultSiteAddress('https://example.org/login'),
      'https://example.org/login',
    );
    expect(vaultSiteAddress('localhost'), 'https://localhost');
    expect(vaultSiteAddress('example'), isNull);
    expect(vaultSiteAddress('two words.org'), isNull);
    expect(vaultSiteAddress('ftp://example.org'), isNull);
    expect(vaultSiteAddress(''), isNull);
  });

  test('an application is named by its id after app://', () {
    expect(vaultAddressApp('app://org.gnome.Fractal'), 'org.gnome.Fractal');
    expect(vaultAddressApp('app://'), isNull);
    expect(vaultAddressApp('https://example.org'), isNull);
    expect(vaultAddressApp('androidapp://com.example'), isNull);
  });

  group('the addresses of an entry', () {
    late List<String> addresses;

    Future<void> show(WidgetTester tester, List<String> initial) async {
      addresses = initial;
      final container = ProviderContainer(
        overrides: [
          appDrawerDesktopEntriesProvider.overrideWith(
            (ref) async => _installed,
          ),
          localizedDesktopEntriesProvider.overrideWith(
            (ref) async => {
              for (final entry in _installed) entry.desktopEntry.id!: entry,
            },
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Material(
              child: SingleChildScrollView(
                child: StatefulBuilder(
                  builder: (context, setState) => VaultAddressEditor(
                    addresses: addresses,
                    onChanged: (changed) => setState(() => addresses = changed),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('show a site by its host, an application by its name, any '
        'other as written', (tester) async {
      await show(tester, [
        'https://example.org/login',
        'app://org.gnome.Fractal',
        'androidapp://com.example',
      ]);
      expect(find.text('example.org'), findsOneWidget);
      expect(find.text('https://example.org/login'), findsOneWidget);
      expect(find.text('Fractal'), findsOneWidget);
      expect(find.text('org.gnome.Fractal'), findsOneWidget);
      expect(find.text('androidapp://com.example'), findsOneWidget);
    });

    testWidgets('are each taken out by their button', (tester) async {
      await show(tester, ['https://example.org', 'app://org.gnome.Fractal']);
      await tester.tap(find.byTooltip('Remove').last);
      await tester.pumpAndSettle();
      expect(addresses, ['https://example.org']);
      expect(find.text('Fractal'), findsNothing);
    });

    Finder field() => find.byType(TextField);

    testWidgets('take an installed application, never one they have', (
      tester,
    ) async {
      await show(tester, ['app://org.gnome.Fractal']);
      await tester.tap(field());
      await tester.pumpAndSettle();
      // Fractal is the entry's already: only once, in the list.
      expect(find.text('Fractal'), findsOneWidget);
      expect(find.text('Alpha'), findsOneWidget);
      await tester.enterText(field(), 'alp');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha'));
      await tester.pumpAndSettle();
      expect(addresses, ['app://org.gnome.Fractal', 'app://alpha']);
      expect(tester.widget<TextField>(field()).controller!.text, isEmpty);
    });

    testWidgets('take the site typed first, on Enter', (tester) async {
      await show(tester, []);
      await tester.enterText(field(), 'matrix.org');
      await tester.pumpAndSettle();
      // The site, then the application of the same name.
      expect(find.text('Add a site'), findsOneWidget);
      expect(find.text('Matrix.org'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(addresses, ['https://matrix.org']);
      // The field keeps the keyboard, for one more.
      expect(tester.widget<TextField>(field()).focusNode!.hasFocus, isTrue);
      await tester.enterText(field(), 'example.org');
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(addresses, ['https://matrix.org', 'https://example.org']);
    });

    testWidgets('take the one the arrows chose', (tester) async {
      await show(tester, []);
      await tester.enterText(field(), 'matrix.org');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(addresses, ['app://im.riot.Riot']);
    });

    testWidgets('refuse what is neither a site nor an application', (
      tester,
    ) async {
      await show(tester, []);
      await tester.enterText(field(), 'zzz');
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Not a web address'), findsOneWidget);
      expect(addresses, isEmpty);
    });
  });
}
