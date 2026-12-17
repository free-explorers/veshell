import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_drawer_desktop_entries.dart';
import 'package:shell/default_applications/provider/default_applications.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/vault/widget/vault_control.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/shared/widget/form/search_field.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/widget/settings/vault_profiles_editor.dart';
import 'package:shell/vault/widget/vault_browser.dart';
import 'package:shell/vault/widget/vault_password_generator.dart';
import 'package:shell/vault/widget/vault_unlock_field.dart';

const _keePass = VaultProfile(
  id: 'k1',
  kind: 'keepass',
  database: '/vaults/Personal.kdbx',
);
const _bitwarden = VaultProfile(
  id: 'b1',
  kind: 'bitwarden',
  email: 'bob@example.org',
  server: 'https://vault.bitwarden.eu',
);

/// The vaults the user added: a KeePass file and a Bitwarden account, first.
class _Profiles extends VaultProfiles {
  _Profiles([this.first = const [_keePass, _bitwarden]]);

  final List<VaultProfile> first;

  @override
  List<VaultProfile> build() => first;

  @override
  VaultProfile add(String kind, {String? database}) {
    final profile = VaultProfile(
      id: 'new${state.length}',
      kind: kind,
      database: database,
    );
    state = [...state, profile];
    return profile;
  }

  @override
  void remove(String id) => state = [
    for (final other in state)
      if (other.id != id) other,
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> calls;
  late Directory home;
  // How the provider answers a new database: made, or refused.
  late String? createFails;
  // The KeePass file's format is older than KDBX 4.
  late bool readOnly;
  // How many entries the vault lists past the first.
  late int moreEntries;

  setUp(() {
    calls = [];
    createFails = null;
    readOnly = false;
    moreEntries = 0;
    home = Directory.systemTemp.createTempSync('vault_control_test');
    Directory('${home.path}/Documents').createSync();
    addTearDown(() => home.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('platform', JSONMethodCodec()),
          (call) async {
            calls.add(call);
            final provider = (call.arguments as Map?)?['provider'];
            return switch (call.method) {
              'vault_sign_out' => {'status': 'not_signed_in'},
              'vault_create' when createFails != null =>
                throw PlatformException(code: createFails!),
              'vault_create' => {
                'status': 'ready',
                'capabilities': {'unlock': 'password', 'lock': true},
              },
              'vault_unlock' => {
                'status': 'ready',
                'capabilities': {
                  'unlock': 'password',
                  'lock': true,
                  'edit': true,
                },
              },
              'vault_entries' => {
                'accounts': [
                  {
                    'id': 'e1',
                    'title': 'Example',
                    'userName': 'alice',
                    'url': 'https://example.org/login',
                  },
                  for (var index = 0; index < moreEntries; index++)
                    {'id': 'm$index', 'title': 'More $index', 'userName': ''},
                ],
                'readOnly': readOnly,
              },
              'vault_entry' => {
                'id': 'e1',
                'title': 'Example',
                'userName': 'alice',
                'urls': ['https://example.org/login'],
                'notes': 'Her notes',
                'hasPassword': true,
                'hasTotp': true,
              },
              'vault_save' => {
                ...((call.arguments as Map)['entry'] as Map),
                'id': 'e1',
                'hasPassword': true,
              },
              'vault_delete' => {'status': 'ready'},
              'vault_reveal' => 'alice-password',
              'vault_status' => {
                'status': switch (provider) {
                  'k1' => 'locked',
                  'b1' => 'ready',
                  _ => 'not_signed_in',
                },
                'capabilities': {'unlock': 'password', 'lock': true},
              },
              _ => null,
            };
          },
        );
  });

  /// Shows [child] (the Helm's card first) with [profiles] added.
  Future<ProviderContainer> show(
    WidgetTester tester, {
    List<VaultProfile> profiles = const [_keePass, _bitwarden],
    Widget? child,
  }) async {
    final container = ProviderContainer(
      overrides: [
        vaultProfilesProvider.overrideWith(() => _Profiles(profiles)),
        vaultLockWithSessionProvider.overrideWithValue(false),
        vaultHomeProvider.overrideWithValue(home.path),
        // As the settings say without a choice of the user's.
        defaultApplicationIdProvider.overrideWith((ref, role) => role.nativeId),
        // Not this machine's applications.
        appDrawerDesktopEntriesProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: CurrentScreenId(
            screenId: 'screen',
            child: Scaffold(
              body: SingleChildScrollView(
                child: child ?? Consumer(builder: _section),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('each vault is a row, named by its manager, then its file or '
      'its account', (tester) async {
    await show(tester);
    expect(find.text('KeePass'), findsOneWidget);
    expect(find.text('Personal'), findsOneWidget);
    expect(find.text('Bitwarden'), findsOneWidget);
    expect(find.text('bob@example.org'), findsOneWidget);
    // A padlock on the locked one alone, in place of its arrow.
    expect(find.byTooltip('Locked'), findsOneWidget);
    expect(_icon(MdiIcons.chevronDown), findsOneWidget);
  });

  testWidgets('no card until a vault is added', (tester) async {
    await show(tester, profiles: const []);
    expect(find.byType(VaultControl), findsNothing);
    expect(find.text('Passwords'), findsNothing);
  });

  testWidgets('a single vault is a row as well', (tester) async {
    await show(tester, profiles: const [_keePass]);
    expect(find.text('Passwords'), findsOneWidget);
    expect(find.text('KeePass'), findsOneWidget);
    expect(find.text('Personal'), findsOneWidget);
    expect(find.byTooltip('Locked'), findsOneWidget);
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    expect(find.byType(VaultUnlockField), findsOneWidget);
  });

  testWidgets('a vault chosen raises the card, which goes back to the vaults', (
    tester,
  ) async {
    await show(tester);
    expect(find.byType(VaultUnlockField), findsNothing);
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    expect(find.byType(VaultUnlockField), findsOneWidget);
    expect(find.text('Manage in the settings'), findsNothing);
    // Its row stays above it, its arrow up: the raised card's way back to
    // its vaults.
    expect(find.byTooltip('Back'), findsNothing);
    expect(_icon(MdiIcons.chevronUp), findsOneWidget);
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    expect(find.byType(VaultUnlockField), findsNothing);
    expect(find.byType(VaultBrowser), findsOneWidget);
    expect(find.text('bob@example.org'), findsOneWidget);
    // Then the card is lowered again.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(VaultBrowser), findsNothing);
    expect(find.text('bob@example.org'), findsOneWidget);
  });

  /// Opens the KeePass vault's row, and the vault.
  Future<void> unlock(WidgetTester tester) async {
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'master');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  List<Object?> argumentsOf(String method) => [
    for (final call in calls)
      if (call.method == method) call.arguments,
  ];

  testWidgets('an opened vault follows its state as it is unlocked', (
    tester,
  ) async {
    await show(tester);
    await unlock(tester);
    expect(find.byType(VaultUnlockField), findsNothing);
    // Back to the vaults, then lowered: unlocked, its arrow.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Locked'), findsNothing);
    expect(_icon(MdiIcons.chevronDown), findsNWidgets(2));
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    // Its settings apart.
    expect(find.text('Lock'), findsNothing);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Lock'), findsOneWidget);
    expect(find.text('Manage in the settings'), findsNothing);
    expect(find.text('Remove'), findsNothing);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Lock'), findsNothing);
    expect(find.text('Example'), findsOneWidget);
  });

  testWidgets('the raised card is lowered by a click outside, from any page', (
    tester,
  ) async {
    await show(tester);
    await unlock(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(790, 590));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(VaultBrowser), findsNothing);
    expect(find.text('Personal'), findsOneWidget);
  });

  testWidgets('an open vault lists its entries, each on a page of its own', (
    tester,
  ) async {
    await show(tester);
    await unlock(tester);
    expect(argumentsOf('vault_entries'), [
      {'provider': 'k1', 'text': ''},
    ]);
    expect(find.text('alice · example.org'), findsOneWidget);
    await tester.tap(find.text('Example'));
    await tester.pumpAndSettle();
    expect(find.text('alice'), findsOneWidget);
    expect(find.text('https://example.org/login'), findsOneWidget);
    expect(find.text('Her notes'), findsOneWidget);

    // The password, shown once asked for; copied by the compositor alone.
    expect(find.text('alice-password'), findsNothing);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pumpAndSettle();
    expect(find.text('alice-password'), findsOneWidget);
    await tester.tap(find.byTooltip('Hide password'));
    await tester.pumpAndSettle();
    expect(find.text('alice-password'), findsNothing);
    await tester.tap(find.byTooltip('Copy the password'));
    await tester.pump();
    expect(argumentsOf('vault_copy'), [
      {'provider': 'k1', 'account': 'e1', 'field': 'password'},
    ]);
    expect(
      find.byTooltip('Copied: cleared from the clipboard in 30 seconds'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 3));
    expect(find.byTooltip('Copy the password'), findsOneWidget);

    // Its one-time code, copied by the compositor alone.
    expect(find.text('One-time code'), findsOneWidget);
    await tester.tap(find.byTooltip('Copy the one-time code'));
    await tester.pump();
    expect(argumentsOf('vault_copy').last, {
      'provider': 'k1',
      'account': 'e1',
      'field': 'totp',
    });
    await tester.pump(const Duration(seconds: 3));

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('alice · example.org'), findsOneWidget);
  });

  testWidgets("an entry's row copies from a menu, and opens its page", (
    tester,
  ) async {
    await show(tester);
    await unlock(tester);
    expect(_icon(MdiIcons.chevronRight), findsWidgets);
    await tester.tap(find.byTooltip('Copy'));
    await tester.pumpAndSettle();
    expect(find.text('Copy the password'), findsOneWidget);
    // It has no code.
    expect(find.text('Copy the one-time code'), findsNothing);
    await tester.tap(find.text('Copy the user name'));
    await tester.pumpAndSettle();
    expect(argumentsOf('vault_copy'), [
      {'provider': 'k1', 'account': 'e1', 'field': 'user_name'},
    ]);
    // Copying opened nothing.
    expect(find.text('Her notes'), findsNothing);
  });

  testWidgets('a long vault scrolls below its search', (tester) async {
    moreEntries = 40;
    await show(tester);
    await unlock(tester);
    // The opened row is over the screen, apart from the card; its list
    // found once, before its first rows scroll away.
    final list = find.byWidget(
      find
          .ancestor(
            of: find.text('More 0'),
            matching: find.byType(CustomScrollView),
          )
          .first
          .evaluate()
          .single
          .widget,
    );
    expect(tester.getSize(list).height, lessThanOrEqualTo(400));
    expect(find.text('More 39'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('More 39'),
      200,
      // The list's own, not its search field's.
      scrollable: find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first,
    );
    expect(find.text('More 39'), findsOneWidget);
    // Its search scrolls with the rows; its row, the way back, stays.
    expect(find.byType(SearchField).hitTestable(), findsNothing);
    expect(find.text('Personal').hitTestable(), findsOneWidget);
  });

  testWidgets('an entry is written, its password generated, or deleted', (
    tester,
  ) async {
    await show(tester);
    await unlock(tester);
    await tester.tap(find.text('Example'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit the entry'), findsOneWidget);
    expect(
      find.text('Left empty, the password stays as it is'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Generate a password'));
    await tester.pump();
    final password = tester
        .widget<TextField>(find.widgetWithText(TextField, 'Password'))
        .controller!
        .text;
    expect(password, hasLength(20));
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(argumentsOf('vault_save'), [
      {
        'provider': 'k1',
        'entry': {
          'id': 'e1',
          'title': 'Example',
          'userName': 'alice',
          'password': password,
          'urls': ['https://example.org/login'],
          'notes': 'Her notes',
        },
      },
    ]);
    // Back on its page.
    expect(find.byTooltip('Edit'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this entry?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(argumentsOf('vault_delete'), [
      {'provider': 'k1', 'account': 'e1'},
    ]);
    expect(find.text('Create a login'), findsOneWidget);
  });

  testWidgets('a new entry needs a title; left empty, it has no password', (
    tester,
  ) async {
    await show(tester);
    await unlock(tester);
    await tester.tap(find.text('Create a login'));
    await tester.pumpAndSettle();
    FilledButton save() =>
        tester.widget(find.widgetWithText(FilledButton, 'Save'));
    expect(save().onPressed, isNull);
    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Nina');
    final field = find.widgetWithText(
      TextField,
      'Add a site or an application',
    );
    Future<void> addSite(String text) async {
      await tester.ensureVisible(field);
      await tester.enterText(field, text);
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    // Typed without its scheme, it is a secure site's.
    await addSite('nina.example');
    await addSite('https://nina.net');
    // A bare word, or one added already, adds nothing.
    await addSite('nina');
    expect(find.text('Not a web address'), findsOneWidget);
    await addSite('NINA.example');
    expect(find.text('nina.example'), findsOneWidget);
    expect(find.text('nina.net'), findsOneWidget);
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(argumentsOf('vault_save'), [
      {
        'provider': 'k1',
        'entry': {
          'title': 'Nina',
          'userName': '',
          'urls': ['https://nina.example', 'https://nina.net'],
          'notes': '',
        },
      },
    ]);
  });

  testWidgets('a vault of an older format is listed, never written', (
    tester,
  ) async {
    readOnly = true;
    await show(tester);
    await unlock(tester);
    expect(
      find.text("Read only: this database's format is older than KDBX 4"),
      findsOneWidget,
    );
    expect(find.text('Create a login'), findsNothing);
    await tester.tap(find.text('Example'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Edit'), findsNothing);
    expect(find.byTooltip('Delete'), findsNothing);
  });

  testWidgets('generating shows how, each change generating another', (
    tester,
  ) async {
    await show(tester);
    await unlock(tester);
    await tester.tap(find.text('Create a login'));
    await tester.pumpAndSettle();
    String password() => tester
        .widget<TextField>(find.widgetWithText(TextField, 'Password'))
        .controller!
        .text;
    expect(find.byType(Slider), findsNothing);
    await tester.tap(find.byTooltip('Generate a password'));
    await tester.pump();
    expect(password(), hasLength(20));
    expect(find.byType(Slider), findsOneWidget);

    // Without symbols, then without digits.
    await tester.tap(find.widgetWithText(FilterChip, '#?!'));
    await tester.pump();
    expect(password(), hasLength(20));
    expect(password(), matches(RegExp(r'^[a-zA-Z0-9]+$')));
    await tester.tap(find.widgetWithText(FilterChip, '0-9'));
    await tester.pump();
    expect(password(), matches(RegExp(r'^[a-zA-Z]+$')));
    // The last kind stays.
    await tester.tap(find.widgetWithText(FilterChip, 'A-Z'));
    await tester.pump();
    expect(password(), matches(RegExp(r'^[a-z]+$')));
    FilterChip chip(String label) =>
        tester.widget(find.widgetWithText(FilterChip, label));
    expect(chip('a-z').onSelected, isNull);

    // Longer: dragged to the end.
    await tester.drag(find.byType(Slider), const Offset(1000, 0));
    await tester.pump();
    expect(password(), hasLength(64));
    // Generated again with the same settings.
    await tester.tap(find.byTooltip('Generate a password'));
    await tester.pump();
    expect(password(), hasLength(64));
    expect(password(), matches(RegExp(r'^[a-z]+$')));
  });

  test('a generated password has each kind of character', () {
    for (var i = 0; i < 50; i++) {
      final password = generatePassword();
      expect(password, hasLength(20));
      for (final kind in [
        RegExp('[a-z]'),
        RegExp('[A-Z]'),
        RegExp('[0-9]'),
        RegExp('[^a-zA-Z0-9]'),
      ]) {
        expect(password, contains(kind));
      }
      expect(password, isNot(contains(RegExp('[lIO01]'))));
    }
    const digits = PasswordRecipe(
      length: 8,
      lowerCase: false,
      upperCase: false,
      symbols: false,
    );
    expect(generatePassword(digits), matches(RegExp(r'^[2-9]{8}$')));
  });

  /// Shows the settings' editor of the vaults.
  Future<ProviderContainer> showSettings(
    WidgetTester tester, {
    List<VaultProfile> profiles = const [_keePass, _bitwarden],
  }) => show(
    tester,
    profiles: profiles,
    child: const VaultProfilesEditor(
      path: vaultProfilesPath,
      property: SettingProperty<List<dynamic>>(name: 'Vaults', description: ''),
    ),
  );

  testWidgets('the settings list the vaults, each on its page', (tester) async {
    await showSettings(tester);
    expect(find.text('KeePass · Locked'), findsOneWidget);
    expect(find.text('Bitwarden · Unlocked'), findsOneWidget);
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    expect(find.text('/vaults/Personal.kdbx'), findsOneWidget);
    expect(
      find.text('None: the master password alone opens the database'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('bob@example.org'), findsOneWidget);
  });

  testWidgets('a removed Bitwarden account is signed out of first', (
    tester,
  ) async {
    final container = await showSettings(tester);
    await tester.tap(find.text('bob@example.org'));
    await tester.pumpAndSettle();
    expect(find.text('vault.bitwarden.eu'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(
      calls.where((call) => call.method == 'vault_sign_out').single.arguments,
      {'provider': 'b1'},
    );
    expect(container.read(vaultProfilesProvider).map((p) => p.id), ['k1']);
    // Back on the vaults.
    expect(find.text('Personal'), findsOneWidget);
  });

  List<String> ids(ProviderContainer container) => [
    for (final profile in container.read(vaultProfilesProvider)) profile.id,
  ];

  Future<void> openAdding(WidgetTester tester) async {
    await tester.tap(find.text('Add a password manager'));
    await tester.pumpAndSettle();
  }

  testWidgets('a vault is added from the settings, the first one too', (
    tester,
  ) async {
    await showSettings(tester, profiles: const []);
    await openAdding(tester);
    expect(find.text('Bitwarden account'), findsOneWidget);
    expect(find.text('KeePass file'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Add a password manager'), findsOneWidget);
  });

  testWidgets('a Bitwarden account is signed in to there, or dropped', (
    tester,
  ) async {
    final container = await showSettings(tester);
    await openAdding(tester);
    await tester.tap(find.text('Bitwarden account'));
    await tester.pumpAndSettle();
    // Its profile is there for the provider, not yet listed.
    expect(ids(container), ['k1', 'b1', 'new2']);
    expect(find.text('Server'), findsOneWidget);
    expect(find.text('bitwarden.com'), findsOneWidget);

    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(ids(container), ['k1', 'b1']);
    expect(find.text('Bitwarden account'), findsOneWidget);

    // Closed while signing in: dropped too.
    await tester.tap(find.text('Bitwarden account'));
    await tester.pumpAndSettle();
    expect(ids(container), ['k1', 'b1', 'new2']);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(ids(container), ['k1', 'b1']);
    expect(container.read(vaultBeingAddedProvider), isNull);
  });

  testWidgets('a new KeePass file is made with its password typed twice', (
    tester,
  ) async {
    final container = await showSettings(tester);
    await openAdding(tester);
    await tester.tap(find.text('KeePass file'));
    await tester.pumpAndSettle();
    expect(find.text('Open a file'), findsOneWidget);
    await tester.tap(find.text('Create a file'));
    await tester.pumpAndSettle();
    final path = '${home.path}/Documents/Passwords.kdbx';
    expect(find.text(path), findsOneWidget);

    Finder field(String label) => find.widgetWithText(TextField, label);
    FilledButton create() =>
        tester.widget(find.widgetWithText(FilledButton, 'Create'));
    await tester.enterText(field('Master password'), 'master');
    await tester.enterText(field('Confirm the master password'), 'mastre');
    await tester.pump();
    expect(find.text('The passwords do not match'), findsOneWidget);
    expect(create().onPressed, isNull);

    await tester.enterText(field('Confirm the master password'), 'master');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();
    expect(
      calls.where((call) => call.method == 'vault_create').single.arguments,
      {'provider': 'new2', 'password': 'master'},
    );
    expect(container.read(vaultProfilesProvider).last.database, path);
    // Back on the vaults, the new one open.
    expect(find.text('Create'), findsNothing);
    expect(find.text('KeePass · Unlocked'), findsOneWidget);
  });

  testWidgets('a new KeePass file is never written over one', (tester) async {
    createFails = 'bad_request';
    final container = await showSettings(tester);
    await openAdding(tester);
    await tester.tap(find.text('KeePass file'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create a file'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Master password'),
      'master',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Confirm the master password'),
      'master',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('A file is already there'), findsOneWidget);
    expect(ids(container), ['k1', 'b1']);
  });
}

/// The Helm's Passwords card, or nothing.
Widget _section(BuildContext context, WidgetRef ref, Widget? _) =>
    vaultSection(ref) ?? const SizedBox.shrink();

Finder _icon(IconData icon) => find.byWidgetPredicate(
  (widget) => widget is ShellIcon && widget.icon == icon,
);
