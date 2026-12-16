import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/widget/vault_account_list.dart';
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
  bool findMayAsk = false;
  String unlock = 'password';
  List<Map<String, String>> accounts = [
    {'id': '1', 'title': 'Example', 'userName': 'alice'},
    {'id': '2', 'title': 'Example', 'userName': 'bob'},
  ];
  String? fillError;
  final calls = <(String, Map<Object?, Object?>)>[];

  Iterable<String> get methods => calls.map((call) => call.$1);

  Object _vault() => {
    'status': status,
    'capabilities': {
      'unlock': unlock,
      'lock': true,
      'search': true,
      'totp': true,
      'find_may_ask': findMayAsk,
    },
  };

  Future<Object?> answer(MethodCall call) async {
    final arguments = call.arguments as Map<Object?, Object?>;
    calls.add((call.method, arguments));
    switch (call.method) {
      case 'vault_status':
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
        return accounts;
      case 'vault_search':
        return [
          for (final account in accounts)
            if (account['userName']!.contains(arguments['text']! as String))
              account,
        ];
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

  ProviderContainer container({
    List<String> providers = const ['fake'],
    List<String> ignored = const [],
    bool showBadge = true,
  }) {
    final container = ProviderContainer(
      overrides: [
        enabledVaultsProvider.overrideWithValue(providers),
        vaultIgnoredSitesProvider.overrideWithValue(ignored),
        vaultShowBadgeProvider.overrideWithValue(showBadge),
        vaultLockWithSessionProvider.overrideWithValue(false),
        vaultKeePassDatabaseProvider.overrideWithValue(null),
        vaultKeePassKeyFileProvider.overrideWithValue(null),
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

    test('nothing, and asks nothing, when the user does not want it', () async {
      expect(await notice(container(providers: const [])), isNull);
      expect(await notice(container(ignored: const [_site])), isNull);
      expect(await notice(container(showBadge: false)), isNull);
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

    Future<void> show(WidgetTester tester) async {
      closed = 0;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container(),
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
  });
}
