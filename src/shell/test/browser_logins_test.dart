import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide Notification;
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/widget/browser_field_logins.dart';
import 'package:shell/browser_app/widget/browser_tab_address_entry.dart';
import 'package:shell/browser_app/widget/browser_tab_logins.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/model/notification.serializable.dart';
import 'package:shell/notification/provider/notification_channel.dart';
import 'package:shell/notification/provider/system_notification_manager.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_browser.dart';
import 'package:shell/vault/widget/vault_login_form.dart';
import 'package:shell/vault/widget/vault_unlock_field.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

const _tile = ApplicationTileId('tile');
const _site = 'https://example.org';

class _Page extends BrowserPageState {
  /// The page the tests start with.
  static BrowserPage first = const BrowserPage(loginOrigin: _site);

  @override
  BrowserPage? build(ApplicationTileId windowId) => first;

  // Set by the tests.
  // ignore: use_setters_to_change_properties
  void show(BrowserPage page) => state = page;
}

/// A Web tile, private when [_Tile.private].
class _Tile extends ApplicationTileState {
  static bool private = false;

  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: 'web', title: 'Web'),
    source: TileSource.native(state: BrowserNativeState(private: private)),
  );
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

  /// The accounts with a one-time code.
  Set<String> withCode = {};
  String? fillError;
  String? saveError;
  final calls = <(String, Map<Object?, Object?>)>[];

  Iterable<String> get methods => calls.map((call) => call.$1);

  Object _vault([Object? provider]) => {
    'status': locked.contains(provider) ? 'locked' : status,
    'capabilities': {
      'unlock': unlock,
      'lock': true,
      'sync': true,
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
      case 'vault_lock':
        status = 'locked';
        return _vault();
      case 'vault_sync':
        return _vault();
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
        return [
          for (final account in accounts)
            {...account, 'hasTotp': withCode.contains(account['id'])},
        ];
      case 'vault_entries':
        final text = (arguments['text']! as String).toLowerCase();
        return {
          'accounts': [
            for (final account in [...accounts, ...others])
              if (account['userName']!.contains(text) ||
                  account['title']!.toLowerCase().contains(text))
                {...account, 'hasTotp': withCode.contains(account['id'])},
          ],
          'readOnly': false,
        };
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
    _Tile.private = false;
    _Page.first = const BrowserPage(loginOrigin: _site);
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
        platformManagerProvider.overrideWithValue(const Stream.empty()),
        applicationTileStateProvider(_tile).overrideWith(_Tile.new),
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

    test('how many have a code, when its page asks one', () async {
      _Page.first = const BrowserPage(loginOrigin: _site, loginIsCode: true);
      compositor.withCode = {'2'};
      expect(await notice(container()), (site: _site, accounts: 1));
      compositor.withCode = {};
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

  /// The logins for the page, as its tab shows them.
  Future<void> showBrowser(
    WidgetTester tester,
    ProviderContainer providers, {
    VoidCallback? onClose,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: providers,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              child: Material(
                child: VaultBrowser(
                  target: const VaultTarget(tile: _tile, site: _site),
                  onClose: onClose,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('the logins', () {
    late int closed;
    late ProviderContainer providers;

    Future<void> show(WidgetTester tester) async {
      closed = 0;
      providers = container();
      await showBrowser(tester, providers, onClose: () => closed++);
    }

    /// Opens the vault, to browse it.
    Future<void> browse(WidgetTester tester) async {
      await tester.tap(find.text('fake'));
      await tester.pumpAndSettle();
    }

    Map<Object?, Object?> filled() =>
        compositor.calls.singleWhere((call) => call.$1 == 'vault_fill_page').$2;

    testWidgets('are below their vault, the first selected', (tester) async {
      await show(tester);
      expect(find.text('fake'), findsOneWidget);
      expect(find.text('alice'), findsOneWidget);
      expect(find.text('bob'), findsOneWidget);
      // Not asked for: the vault's other entries are browsed.
      expect(find.text('carol'), findsNothing);
      expect(compositor.methods, isNot(contains('vault_fill_page')));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(filled(), {
        'provider': 'fake',
        'tileId': 'tile',
        'account': '2',
        'origin': _site,
      });
      expect(closed, 1);
    });

    testWidgets('show their entry, without filling', (tester) async {
      await show(tester);
      await tester.tap(find.byTooltip('Show the entry').first);
      await tester.pumpAndSettle();
      expect(find.text('Her notes'), findsOneWidget);
      expect(compositor.methods, isNot(contains('vault_fill_page')));
      // Back to the logins, then closed.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      expect(closed, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(closed, 1);
    });

    testWidgets('copy the code of one with a code, without filling', (
      tester,
    ) async {
      compositor.withCode = {'2'};
      await show(tester);
      // Each row copies from a menu of its own: bob's, the second.
      expect(find.byTooltip('Copy'), findsNWidgets(2));
      await tester.tap(find.byTooltip('Copy').at(1));
      await tester.pumpAndSettle();
      expect(find.text('Copy the user name'), findsOneWidget);
      expect(find.text('Copy the password'), findsOneWidget);
      await tester.tap(find.text('Copy the one-time code'));
      await tester.pumpAndSettle();
      expect(compositor.methods, isNot(contains('vault_fill_page')));
      expect(
        compositor.calls.where((call) => call.$1 == 'vault_copy').single.$2,
        {'provider': 'fake', 'account': '2', 'field': 'totp'},
      );
      await tester.pump(const Duration(seconds: 3));

      // Filling does not copy it: the site may not ask for it.
      await tester.tap(find.text('bob'));
      await tester.pumpAndSettle();
      expect(filled()['account'], '2');
      expect(
        compositor.methods.where((method) => method == 'vault_copy'),
        hasLength(1),
      );
      expect(_notices(providers), isEmpty);
    });

    testWidgets('with a code fill the field a page asks it in', (tester) async {
      _Page.first = const BrowserPage(loginOrigin: _site, loginIsCode: true);
      compositor.withCode = {'2'};
      await show(tester);
      expect(find.text('alice'), findsNothing);
      expect(find.text('Create a login'), findsNothing);
      await tester.tap(find.text('bob'));
      await tester.pumpAndSettle();
      expect(filled(), {
        'provider': 'fake',
        'tileId': 'tile',
        'account': '2',
        'origin': _site,
        'isCode': true,
      });
      expect(closed, 1);
      // Nothing to add to its entry: it was not asked for.
      expect(_notices(providers), isEmpty);
    });

    testWidgets('without a code leave a code field alone', (tester) async {
      _Page.first = const BrowserPage(loginOrigin: _site, loginIsCode: true);
      await show(tester);
      // Nothing below the vault.
      expect(find.text('alice'), findsNothing);
      expect(find.text('Create a login'), findsNothing);
      await browse(tester);
      expect(find.text('alice'), findsNothing);
      expect(find.text('carol'), findsNothing);
      expect(find.text('Create a login'), findsNothing);
    });

    testWidgets('copy no code of one without', (tester) async {
      await show(tester);
      await tester.tap(find.byTooltip('Copy').at(1));
      await tester.pumpAndSettle();
      expect(find.text('Copy the one-time code'), findsNothing);
      await tester.tap(find.text('Copy the password'));
      await tester.pumpAndSettle();
      expect(
        compositor.calls.where((call) => call.$1 == 'vault_copy').single.$2,
        {'provider': 'fake', 'account': '2', 'field': 'password'},
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.text('bob'));
      await tester.pumpAndSettle();
      expect(filled()['account'], '2');
      expect(_notices(providers), isEmpty);
    });

    testWidgets("are browsed with the vault's others, first", (tester) async {
      await show(tester);
      await browse(tester);
      // Its row stays above it, the way back.
      expect(find.text('fake'), findsOneWidget);
      final rows = [
        for (final name in ['Create a login', 'alice', 'bob', 'carol'])
          tester.getTopLeft(find.text(name)).dy,
      ];
      expect(rows, [...rows]..sort());
      expect(find.byTooltip('More'), findsOneWidget);
      expect(find.byTooltip('New entry'), findsNothing);
      // The search selects the first of the page's: Enter fills it.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(filled()['account'], '1');
    });

    testWidgets('are searched', (tester) async {
      await show(tester);
      await browse(tester);
      await tester.enterText(find.byType(TextField), 'bo');
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(find.text('alice'), findsNothing);
      expect(find.text('Create a login'), findsNothing);
      await tester.tap(find.text('bob'));
      await tester.pumpAndSettle();
      expect(filled()['account'], '2');
    });

    testWidgets('searched fill the first found, Enter pressed at once', (
      tester,
    ) async {
      await show(tester);
      await browse(tester);
      await tester.enterText(find.byType(TextField), 'car');
      // Before the vault answered: the rows are still the last search's.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(compositor.methods, isNot(contains('vault_fill_page')));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(filled()['account'], '3');
    });

    testWidgets('come once the vault is opened', (tester) async {
      compositor.status = 'locked';
      await show(tester);
      expect(find.text('alice'), findsNothing);
      await browse(tester);
      await tester.enterText(find.byType(TextField), 'wrong');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Wrong password'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'master');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      expect(find.text('carol'), findsOneWidget);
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

    testWidgets('a vault locked from its menu asks to open it again', (
      tester,
    ) async {
      await show(tester);
      await browse(tester);
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lock'));
      await tester.pumpAndSettle();
      expect(compositor.methods, contains('vault_lock'));
      expect(find.byType(VaultUnlockField), findsOneWidget);
    });

    testWidgets('a vault synchronized from its menu is listed again', (
      tester,
    ) async {
      await show(tester);
      await browse(tester);
      final listed = compositor.methods.where((m) => m == 'vault_entries');
      final before = listed.length;
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synchronize'));
      await tester.pumpAndSettle();
      expect(compositor.methods, contains('vault_sync'));
      expect(listed.length, greaterThan(before));
      expect(find.text('alice'), findsOneWidget);
    });

    Future<void> fillFound(WidgetTester tester, String userName) async {
      await show(tester);
      await browse(tester);
      await tester.tap(find.text(userName));
      await tester.pumpAndSettle();
    }

    testWidgets('of another site offer to add the site to their entry', (
      tester,
    ) async {
      await fillFound(tester, 'carol');
      expect(filled()['account'], '3');
      final notice = _notices(providers).single.dbusNotification;
      expect(notice.summary, 'Add example.org to “Other”?');
      expect(notice.actions, ['not-now', 'Not now', 'add', 'Add']);
    });

    testWidgets('of a private page offer nothing', (tester) async {
      _Tile.private = true;
      await fillFound(tester, 'carol');
      expect(filled()['account'], '3');
      expect(_notices(providers), isEmpty);
    });

    testWidgets('the site has already offer nothing', (tester) async {
      await fillFound(tester, 'alice');
      expect(filled()['account'], '1');
      expect(_notices(providers), isEmpty);
    });

    testWidgets('of a vault that cannot be written are its only ones', (
      tester,
    ) async {
      compositor.edit = false;
      await show(tester);
      await browse(tester);
      expect(find.text('bob'), findsOneWidget);
      expect(find.text('carol'), findsNothing);
      expect(find.text('Create a login'), findsNothing);
      expect(compositor.methods, isNot(contains('vault_entries')));
    });
  });

  testWidgets('the logins of several vaults are below each', (tester) async {
    compositor.locked = {'other'};
    var closed = 0;
    final providers = container(providers: const ['fake', 'other']);
    await showBrowser(tester, providers, onClose: () => closed++);
    expect(find.text('fake'), findsOneWidget);
    expect(find.text('other'), findsOneWidget);
    expect(find.text('alice'), findsOneWidget);
    expect(find.byTooltip('Locked'), findsOneWidget);

    // The locked one is opened, then browsed.
    await tester.tap(find.text('other'));
    await tester.pumpAndSettle();
    expect(find.byType(VaultUnlockField), findsOneWidget);
    expect(find.text('alice'), findsNothing);
    await tester.enterText(find.byType(TextField), 'master');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('carol'), findsOneWidget);

    // Escape goes back to the vaults, then closes.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('alice'), findsNWidgets(2));
    expect(closed, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(closed, 1);
  });

  group('a site without a login', () {
    late ProviderContainer providers;

    Future<void> show(WidgetTester tester) async {
      compositor.accounts = [];
      providers = container();
      await showBrowser(tester, providers);
    }

    testWidgets('offers to create one, saved then filled', (tester) async {
      await show(tester);
      // Nothing below the vault: browsed, creating one comes first, selected.
      expect(find.text('Create a login'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(VaultLoginForm), findsOneWidget);
      expect(find.widgetWithText(TextField, 'example.org'), findsOneWidget);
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
      await tester.tap(find.text('fake'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create a login'));
      await tester.pumpAndSettle();
      final save = find.widgetWithText(FilledButton, 'Save and fill');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(find.byKey(const ValueKey('password')), 'p4ss');
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      // Cancelled: back to the vault.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Create a login'), findsOneWidget);
      expect(find.byType(VaultLoginForm), findsNothing);
    });

    testWidgets('in a vault that cannot be written offers nothing', (
      tester,
    ) async {
      compositor.edit = false;
      await show(tester);
      await tester.tap(find.text('fake'));
      await tester.pumpAndSettle();
      expect(find.text('No entries'), findsOneWidget);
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
      providers.read(browserLoginListProvider(_tile).notifier).show();
      await tester.pumpAndSettle();
      await tester.tap(find.text('fake'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create a login'));
      await tester.pumpAndSettle();
      expect(find.byType(VaultLoginForm), findsOneWidget);
      await tester.longPress(find.byTooltip('Generate a password'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Generate a password'), findsOneWidget);
    });
  });

  group('below a login field', () {
    late ProviderContainer providers;

    Future<void> show(WidgetTester tester) async {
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
    }

    testWidgets('a single entry opens the logins below the tab', (
      tester,
    ) async {
      await show(tester);
      expect(find.text('Fill the login'), findsOneWidget);
      expect(find.text('Accounts for this login: 2'), findsOneWidget);
      expect(find.text('alice'), findsNothing);
      await tester.tap(find.text('Fill the login'));
      await tester.pumpAndSettle();
      expect(providers.read(browserLoginListProvider(_tile)), isTrue);
      expect(providers.read(browserLoginFieldStateProvider(_tile)), isNull);
    });

    testWidgets('nothing without a vault that can be opened', (tester) async {
      compositor.status = 'not_running';
      await show(tester);
      expect(find.text('Fill the login'), findsNothing);
    });
  });

  group('the offer to add a site', () {
    const offer = (provider: 'fake', account: '3', title: 'Other', site: _site);
    late ProviderContainer providers;

    void show() {
      providers = container();
      addTearDown(providers.dispose);
      providers.read(vaultNoticesProvider.notifier).offerSite(_tile, offer);
    }

    Future<void> answer(String action) async {
      providers
          .read(systemNotificationManagerProvider.notifier)
          .act(_notices(providers).single.id, action);
      await pumpEventQueue();
    }

    test('is below the tab, waiting for an answer', () async {
      show();
      final notice = _notices(providers).single;
      expect(notice.targetWindowId, _tile);
      expect(notice.dbusNotification.summary, 'Add example.org to “Other”?');
      expect(notice.dbusNotification.expireTimeout, 0);
    });

    test('adds it to the entry, kept as it is otherwise', () async {
      show();
      await answer('add');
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
      expect(_notices(providers), isEmpty);
    });

    test('goes when declined, writing nothing', () async {
      show();
      await answer('not-now');
      expect(_notices(providers), isEmpty);
      expect(compositor.methods, isNot(contains('vault_save')));
    });

    test('goes when closed, writing nothing', () async {
      show();
      providers
          .read(systemNotificationManagerProvider.notifier)
          .dismiss(
            _notices(providers).single.id,
            windowNotificationChannel(_tile),
          );
      expect(_notices(providers), isEmpty);
      expect(compositor.methods, isNot(contains('vault_save')));
    });

    test('comes back, saying why, when the entry cannot be written', () async {
      compositor.saveError = 'read_only';
      show();
      await answer('add');
      final notice = _notices(providers).single.dbusNotification;
      expect(notice.body, 'This entry cannot be changed here');
      expect(notice.actions, contains('add'));
    });
  });
}

/// What the shell says below tile [_tile]'s tab.
List<Notification> _notices(ProviderContainer providers) => providers
    .read(notificationChannelProvider(windowNotificationChannel(_tile)))
    .toList();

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
