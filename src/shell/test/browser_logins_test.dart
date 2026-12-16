import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/widget/browser_field_logins.dart';
import 'package:shell/browser_app/widget/browser_tab_logins.dart';
import 'package:shell/browser_app/widget/browser_tab_address_entry.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_account_list.dart';
import 'package:shell/vault/widget/vault_login_form.dart';
import 'package:shell/vault/widget/vault_site_card.dart';
import 'package:shell/vault/widget/vault_unlock_field.dart';
import 'package:shell/window/model/window_id.serializable.dart';

const _tile = ApplicationTileId('tile');
const _site = 'https://example.org';

class _Page extends BrowserPageState {
  @override
  BrowserPage? build(ApplicationTileId windowId) =>
      const BrowserPage(loginOrigin: _site);

  // Set by the tests.
  // ignore: use_setters_to_change_properties
  void show(BrowserPage page) => state = page;
}

/// The compositor, with one vault.
class _Compositor {
  String status = 'ready';

  /// The vaults locked whatever [status] says.
  Set<String> locked = {};
  bool findMayAsk = false;
  String unlock = 'password';
  List<Map<String, String>> accounts = [
    {'id': '1', 'title': 'Example', 'userName': 'alice'},
    {'id': '2', 'title': 'Example', 'userName': 'bob'},
  ];

  /// Found by search alone: of another site.
  List<Map<String, String>> others = [
    {'id': '3', 'title': 'Other', 'userName': 'carol'},
  ];
  bool edit = true;
  String? fillError;
  String? saveError;
  final calls = <(String, Map<Object?, Object?>)>[];

  Iterable<String> get methods => calls.map((call) => call.$1);

  Object _vault([Object? provider]) => {
    'status': locked.contains(provider) ? 'locked' : status,
    'capabilities': {
      'unlock': unlock,
      'lock': true,
      'search': true,
      'totp': true,
      'find_may_ask': findMayAsk,
      'edit': edit,
    },
  };

  Future<Object?> answer(MethodCall call) async {
    final arguments = call.arguments as Map<Object?, Object?>;
    calls.add((call.method, arguments));
    switch (call.method) {
      case 'vault_status':
        return _vault(arguments['provider']);
      case 'vault_unlock':
        if (unlock == 'password' && arguments['password'] != 'master') {
          throw PlatformException(code: 'wrong_password');
        }
        status = 'ready';
        return _vault();
      case 'vault_page_accounts':
        if (findMayAsk && arguments['asked'] != true) {
          throw PlatformException(code: 'may_ask');
        }
        return accounts;
      case 'vault_search':
        return [
          for (final account in [...accounts, ...others])
            if (account['userName']!.contains(arguments['text']! as String))
              account,
        ];
      case 'vault_entry':
        return {
          'id': arguments['account'],
          'title': 'Other',
          'userName': 'carol',
          'urls': ['https://other.org'],
          'notes': 'Her notes',
          'hasPassword': true,
        };
      case 'vault_save':
        if (saveError case final error?) {
          throw PlatformException(code: error);
        }
        final entry = arguments['entry']! as Map<Object?, Object?>;
        return {...entry, 'id': entry['id'] ?? '9', 'hasPassword': true};
      case 'vault_fill_page':
        if (fillError case final error?) {
          throw PlatformException(code: error);
        }
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Compositor compositor;

  setUp(() {
    compositor = _Compositor();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('platform', JSONMethodCodec()),
          compositor.answer,
        );
  });

  ProviderContainer container({List<String> providers = const ['fake']}) {
    final container = ProviderContainer(
      overrides: [
        vaultProfilesProvider.overrideWith(
          () => _Profiles([
            for (final id in providers) VaultProfile(id: id, kind: id),
          ]),
        ),
        vaultLockWithSessionProvider.overrideWithValue(false),
        browserPageStateProvider(_tile).overrideWith(_Page.new),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  /// What the tab ends up saying, once the vault told its status.
  Future<BrowserLoginNotice?> notice(ProviderContainer container) async {
    container.listen(browserLoginNoticeProvider(_tile), (_, _) {});
    await pumpEventQueue();
    return container.read(browserLoginNoticeProvider(_tile)).value;
  }

  group('a tab tells', () {
    test('how many accounts its page has', () async {
      expect(await notice(container()), (site: _site, accounts: 2));
    });

    test('that a locked vault may have one, without opening it', () async {
      compositor.status = 'locked';
      expect(await notice(container()), (site: _site, accounts: null));
      expect(compositor.methods, isNot(contains('vault_unlock')));
      expect(compositor.methods, isNot(contains('vault_page_accounts')));
    });

    test('that a manager which may ask its user may have one, without '
        'asking', () async {
      compositor.findMayAsk = true;
      expect(await notice(container()), (site: _site, accounts: null));
      expect(compositor.methods, isNot(contains('vault_page_accounts')));
    });

    test('nothing without an account, nor a usable vault', () async {
      compositor.accounts = [];
      expect(await notice(container()), isNull);
      compositor.status = 'not_installed';
      expect(await notice(container()), isNull);
    });

    test('nothing, and asks nothing, without a vault', () async {
      expect(await notice(container(providers: const [])), isNull);
      expect(compositor.calls, isEmpty);
    });
  });

  test('the accounts close with the login they are for', () async {
    final providers = container()
      ..listen(browserLoginListProvider(_tile), (_, _) {});
    providers.read(browserLoginListProvider(_tile).notifier).show();
    expect(providers.read(browserLoginListProvider(_tile)), isTrue);
    (providers.read(browserPageStateProvider(_tile).notifier) as _Page).show(
      const BrowserPage(),
    );
    await pumpEventQueue();
    expect(providers.read(browserLoginListProvider(_tile)), isFalse);
  });

  group('the accounts', () {
    late int closed;
    late ProviderContainer providers;

    Future<void> show(WidgetTester tester) async {
      closed = 0;
      providers = container()
        ..listen(vaultSiteOfferStateProvider(_tile), (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: providers,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: VaultAccountList.width,
                child: VaultAccountList(
                  tile: _tile,
                  site: _site,
                  onClose: () => closed++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Map<Object?, Object?> filled() =>
        compositor.calls.singleWhere((call) => call.$1 == 'vault_fill_page').$2;

    testWidgets('fill the page with the one selected', (tester) async {
      await show(tester);
      expect(find.text('alice'), findsOneWidget);
      expect(compositor.methods, isNot(contains('vault_fill_page')));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(filled(), {
        'provider': 'fake',
        'tileId': 'tile',
        'account': '2',
        'origin': _site,
      });
      expect(closed, 1);
    });

    testWidgets('are searched', (tester) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), 'bo');
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(find.text('alice'), findsNothing);
      await tester.tap(find.text('bob'));
      await tester.pumpAndSettle();
      expect(filled()['account'], '2');
    });

    testWidgets('come once the vault is opened', (tester) async {
      compositor.status = 'locked';
      await show(tester);
      expect(find.text('alice'), findsNothing);
      await tester.enterText(find.byType(TextField), 'wrong');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Wrong password'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'master');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      // Not left in the search.
      expect(find.text('master'), findsNothing);
    });

    testWidgets('say why one was not filled, and stay', (tester) async {
      compositor.fillError = 'protected';
      await show(tester);
      await tester.tap(find.text('alice'));
      await tester.pumpAndSettle();
      expect(find.textContaining('keeps this password'), findsOneWidget);
      expect(closed, 0);
    });

    testWidgets('close on Escape', (tester) async {
      await show(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(closed, 1);
    });

    Future<void> fillFound(WidgetTester tester, String userName) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), userName.substring(0, 3));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      await tester.tap(find.text(userName));
      await tester.pumpAndSettle();
    }

    testWidgets('found by search offer to add the site to their entry', (
      tester,
    ) async {
      await fillFound(tester, 'carol');
      expect(filled()['account'], '3');
      expect(providers.read(vaultSiteOfferStateProvider(_tile)), (
        provider: 'fake',
        account: '3',
        title: 'Other',
        site: _site,
      ));
    });

    testWidgets('the site has already offer nothing', (tester) async {
      await fillFound(tester, 'alice');
      expect(filled()['account'], '1');
      expect(providers.read(vaultSiteOfferStateProvider(_tile)), isNull);
    });

    testWidgets('of a vault that cannot be written offer nothing', (
      tester,
    ) async {
      compositor.edit = false;
      await fillFound(tester, 'carol');
      expect(filled()['account'], '3');
      expect(providers.read(vaultSiteOfferStateProvider(_tile)), isNull);
    });
  });

  group('the accounts of several vaults', () {
    late ProviderContainer providers;
    var closed = 0;

    Future<void> show(WidgetTester tester) async {
      closed = 0;
      providers = container(providers: const ['fake', 'other']);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: providers,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: VaultAccountList.width,
                child: VaultAccountList(
                  tile: _tile,
                  site: _site,
                  onClose: () => closed++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('start with the vaults, then show the one chosen', (
      tester,
    ) async {
      compositor.locked = {'other'};
      await show(tester);
      expect(find.text('fake'), findsOneWidget);
      expect(find.text('2 accounts'), findsOneWidget);
      expect(find.text('other'), findsOneWidget);
      expect(find.text('Locked'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('alice'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      expect(find.text('bob'), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(compositor.methods, isNot(contains('vault_fill_page')));

      // Escape goes back to the vaults, then closes.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsNothing);
      expect(find.text('2 accounts'), findsOneWidget);
      expect(closed, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(VaultUnlockField), findsOneWidget);
      expect(find.text('alice'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(closed, 1);
    });

    testWidgets('with a single account fill it once chosen', (tester) async {
      compositor.accounts = [
        {'id': '1', 'title': 'Example', 'userName': 'alice'},
      ];
      await show(tester);
      // Each vault says the account it would fill.
      expect(find.text('alice'), findsNWidgets(2));
      await tester.tap(find.text('other'));
      await tester.pumpAndSettle();
      final filled = compositor.calls
          .singleWhere((call) => call.$1 == 'vault_fill_page')
          .$2;
      expect(filled['provider'], 'other');
      expect(filled['account'], '1');
      expect(closed, 1);
    });
  });

  group('a site without an account', () {
    late ProviderContainer providers;

    Future<void> show(WidgetTester tester) async {
      compositor.accounts = [];
      providers = container();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: providers,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: VaultAccountList.width,
                child: VaultAccountList(
                  tile: _tile,
                  site: _site,
                  onClose: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('offers to create a login, saved then filled', (tester) async {
      await show(tester);
      expect(find.text('No account for example.org'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(VaultLoginForm), findsOneWidget);
      expect(find.widgetWithText(TextField, 'example.org'), findsOneWidget);
      // The search field it replaced had the keyboard.
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('userName')))
            .focusNode!
            .hasFocus,
        isTrue,
      );
      await tester.enterText(find.byKey(const ValueKey('userName')), 'dan');
      await tester.tap(find.byTooltip('Generate a password'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save and fill'));
      // Busy until the list is closed, which the test leaves to its host.
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final saved = compositor.calls
          .singleWhere((call) => call.$1 == 'vault_save')
          .$2;
      final entry = saved['entry']! as Map<Object?, Object?>;
      expect(entry['title'], 'example.org');
      expect(entry['userName'], 'dan');
      expect(entry['urls'], [_site]);
      expect((entry['password']! as String).length, 20);
      final filled = compositor.calls
          .singleWhere((call) => call.$1 == 'vault_fill_page')
          .$2;
      expect(filled['account'], '9');
    });

    testWidgets('needs a password to save', (tester) async {
      await show(tester);
      await tester.tap(find.text('Create a login'));
      await tester.pumpAndSettle();
      final save = find.widgetWithText(FilledButton, 'Save and fill');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(find.byKey(const ValueKey('password')), 'p4ss');
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    });

    testWidgets('of a vault that cannot be written offers nothing', (
      tester,
    ) async {
      compositor.edit = false;
      await show(tester);
      expect(find.text('No account for example.org'), findsOneWidget);
      expect(find.text('Create a login'), findsNothing);
    });

    testWidgets('below the tab show their tooltips', (tester) async {
      compositor.accounts = [];
      providers = container();
      await providers.read(vaultsProvider.notifier).refresh('fake');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: providers,
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Material(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BrowserTabAnchor(
                    windowId: _tile,
                    child: SizedBox(width: 200, height: 40),
                  ),
                  BrowserTabLogins(windowId: _tile),
                ],
              ),
            ),
          ),
        ),
      );
      providers.read(vaultNewLoginProvider(_tile).notifier).ask('fake');
      providers.read(browserLoginListProvider(_tile).notifier).show();
      await tester.pumpAndSettle();
      expect(find.byType(VaultLoginForm), findsOneWidget);
      await tester.longPress(find.byTooltip('Generate a password'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Generate a password'), findsOneWidget);
    });

    testWidgets('below a field opens the creation below the tab', (
      tester,
    ) async {
      compositor.accounts = [];
      providers = ProviderContainer(
        overrides: [
          vaultProfilesProvider.overrideWith(
            () => _Profiles([const VaultProfile(id: 'fake', kind: 'fake')]),
          ),
          vaultLockWithSessionProvider.overrideWithValue(false),
          browserPageStateProvider(_tile).overrideWith(_Page.new),
          browserLoginFieldStateProvider(_tile).overrideWith(_Field.new),
        ],
      );
      addTearDown(providers.dispose);
      await providers.read(vaultsProvider.notifier).refresh('fake');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: providers,
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BrowserFieldLogins(windowId: _tile),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create a login'));
      await tester.pumpAndSettle();
      expect(providers.read(browserLoginListProvider(_tile)), isTrue);
      expect(providers.read(vaultNewLoginProvider(_tile)), 'fake');
    });
  });

  group('the offer to add a site', () {
    const offer = (provider: 'fake', account: '3', title: 'Other', site: _site);
    late ProviderContainer providers;

    Future<void> show(WidgetTester tester) async {
      providers = container()
        ..listen(vaultSiteOfferStateProvider(_tile), (_, _) {});
      providers.read(vaultSiteOfferStateProvider(_tile).notifier).offer(offer);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: providers,
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Material(
              child: VaultSiteCard(windowId: _tile, offer: offer),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('adds it to the entry, kept as it is otherwise', (
      tester,
    ) async {
      await show(tester);
      expect(find.text('Add example.org to “Other”?'), findsOneWidget);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      final saved = compositor.calls.singleWhere(
        (call) => call.$1 == 'vault_save',
      );
      expect(saved.$2, {
        'provider': 'fake',
        'entry': {
          'id': '3',
          'title': 'Other',
          'userName': 'carol',
          'urls': ['https://other.org', _site],
          'notes': 'Her notes',
        },
      });
      expect(providers.read(vaultSiteOfferStateProvider(_tile)), isNull);
    });

    testWidgets('goes when declined, writing nothing', (tester) async {
      await show(tester);
      await tester.tap(find.text('Not now'));
      await tester.pump();
      expect(providers.read(vaultSiteOfferStateProvider(_tile)), isNull);
      expect(compositor.methods, isNot(contains('vault_save')));
    });

    testWidgets('stays, saying why, when the entry cannot be written', (
      tester,
    ) async {
      compositor.saveError = 'read_only';
      await show(tester);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(find.text('This entry cannot be changed here'), findsOneWidget);
      expect(providers.read(vaultSiteOfferStateProvider(_tile)), offer);
    });
  });
}

/// The vaults the user added.
class _Field extends BrowserLoginFieldState {
  @override
  BrowserLoginField? build(ApplicationTileId windowId) =>
      const BrowserLoginField(x: 10, y: 10, width: 300, height: 30);
}

class _Profiles extends VaultProfiles {
  _Profiles(this.profiles);

  final List<VaultProfile> profiles;

  @override
  List<VaultProfile> build() => profiles;
}
