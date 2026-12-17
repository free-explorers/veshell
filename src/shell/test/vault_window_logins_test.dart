import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/provider/notification_channel.dart';
import 'package:shell/notification/provider/system_notification_manager.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/widget/vault_browser.dart';
import 'package:shell/vault/widget/vault_window_logins.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

const _tile = ApplicationTileId('tile');

/// Another application's tile: not a Web page, never private.
class _Tile extends ApplicationTileState {
  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: 'org.example.Mail'),
  );
}

const _window = 'window-1';

class _Entry extends LocalizedDesktopEntryForId {
  @override
  Future<LocalizedDesktopEntry?> build(String appId) async =>
      appId == 'alpha-bin'
      ? LocalizedDesktopEntry(
          desktopEntry: const DesktopEntry(entries: {}, id: 'alpha.desktop'),
          entries: {DesktopEntryKey.name.string: 'Alpha'},
        )
      : null;
}

class _Profiles extends VaultProfiles {
  @override
  List<VaultProfile> build() => const [VaultProfile(id: 'fake', kind: 'fake')];
}

/// The compositor, with one open vault.
class _Compositor {
  String? fillError;
  List<Map<String, String>> accounts = [
    {'id': '1', 'title': 'Alpha', 'userName': 'alice'},
  ];
  final calls = <(String, Map<Object?, Object?>)>[];

  Iterable<String> get methods => calls.map((call) => call.$1);

  Map<Object?, Object?> call(String method) =>
      calls.singleWhere((call) => call.$1 == method).$2;

  Future<Object?> answer(MethodCall call) async {
    final arguments = call.arguments as Map<Object?, Object?>;
    calls.add((call.method, arguments));
    switch (call.method) {
      case 'vault_status':
        return {
          'status': 'ready',
          'capabilities': {
            'unlock': 'password',
            'lock': true,
            'search': true,
            'totp': false,
            'find_may_ask': false,
            'edit': true,
          },
        };
      case 'vault_window_accounts':
        return accounts;
      case 'vault_entries':
        return {
          'accounts': [
            for (final account in [
              ...accounts,
              {'id': '3', 'title': 'Other', 'userName': 'carol'},
            ])
              if (account['userName']!.contains(arguments['text']! as String))
                account,
          ],
        };
      case 'vault_entry':
        return {
          'id': arguments['account'],
          'title': 'Other',
          'userName': 'carol',
          'urls': <String>[],
          'notes': '',
          'hasPassword': true,
        };
      case 'vault_save':
        final entry = arguments['entry']! as Map<Object?, Object?>;
        return {...entry, 'id': entry['id'] ?? '9', 'hasPassword': true};
      case 'vault_fill_window':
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
  late ProviderContainer providers;
  late FocusNode windowFocus;

  setUp(() {
    compositor = _Compositor();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('platform', JSONMethodCodec()),
          compositor.answer,
        );
  });

  Future<void> show(
    WidgetTester tester, {
    String appId = 'alpha-bin',
    bool open = true,
  }) async {
    windowFocus = FocusNode(debugLabel: 'window');
    addTearDown(windowFocus.dispose);
    providers = ProviderContainer(
      overrides: [
        vaultProfilesProvider.overrideWith(_Profiles.new),
        vaultLockWithSessionProvider.overrideWithValue(false),
        localizedDesktopEntryForIdProvider(appId).overrideWith(_Entry.new),
        platformManagerProvider.overrideWithValue(const Stream.empty()),
        applicationTileStateProvider(_tile).overrideWith(_Tile.new),
      ],
    );
    addTearDown(providers.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: providers,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Stack(
            children: [
              Focus(focusNode: windowFocus, child: const SizedBox.expand()),
              Align(
                alignment: Alignment.topLeft,
                child: VaultTabAnchor(
                  tile: _tile,
                  child: VaultWindowLoginButton(
                    tile: _tile,
                    windows: const {_window, 'dialog-1'},
                    appId: appId,
                  ),
                ),
              ),
              VaultWindowLogins(
                tile: _tile,
                window: _window,
                appId: appId,
                windowFocus: windowFocus,
              ),
            ],
          ),
        ),
      ),
    );
    windowFocus.requestFocus();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    if (open) {
      providers.read(vaultWindowLoginListProvider(_tile).notifier).show();
      await tester.pumpAndSettle();
    }
  }

  bool shown() => providers.read(vaultWindowLoginListProvider(_tile));

  /// The compositor says which window's password field has the keyboard.
  Future<void> passwordField(WidgetTester tester, String? window) async {
    const codec = JSONMethodCodec();
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'veshell/vault',
      codec.encodeMethodCall(
        MethodCall('vault_password_field', {'window': window}),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
  }

  testWidgets('show no key without an account for the application', (
    tester,
  ) async {
    compositor.accounts = [];
    await show(tester, open: false);
    await passwordField(tester, _window);
    expect(find.byKey(const ValueKey('vault-window-login')), findsNothing);
    await passwordField(tester, null);
  });

  testWidgets('show the key in the tab while a password field has it', (
    tester,
  ) async {
    await show(tester, open: false);
    final key = find.byKey(const ValueKey('vault-window-login'));
    expect(key, findsNothing);
    await passwordField(tester, _window);
    expect(key, findsOneWidget);
    // As many accounts as the application has, never asking the user.
    expect(find.byTooltip('Accounts for this login: 1'), findsOneWidget);
    expect([
      for (final (method, arguments) in compositor.calls)
        if (method == 'vault_window_accounts') arguments['asked'],
    ], everyElement(isFalse));
    // Its dialog's field too; another tile's window's, not.
    await passwordField(tester, 'dialog-1');
    expect(key, findsOneWidget);
    await passwordField(tester, 'window-2');
    expect(key, findsNothing);
    await passwordField(tester, _window);
    await tester.tap(key);
    await tester.pumpAndSettle();
    expect(shown(), isTrue);
    expect(find.text('alice'), findsOneWidget);
    // Below the tab.
    expect(
      tester.getTopLeft(find.byType(VaultBrowser)).dy,
      greaterThan(tester.getBottomLeft(key).dy),
    );
    // The key closes it again.
    await tester.tap(key);
    await tester.pumpAndSettle();
    expect(shown(), isFalse);
    await passwordField(tester, null);
    expect(key, findsNothing);
  });

  testWidgets("list the accounts of the window's application", (tester) async {
    await show(tester);
    expect(compositor.call('vault_window_accounts'), {
      'provider': 'fake',
      'windowId': _window,
      'app': 'app://alpha',
      'asked': true,
    });
    expect(find.text('alice'), findsOneWidget);
    expect(windowFocus.hasFocus, isFalse);
  });

  testWidgets('type the one chosen into the window, which gets the keyboard', (
    tester,
  ) async {
    await show(tester);
    var hadKeyboard = false;
    compositor.calls.clear();
    final answer = compositor.answer;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('platform', JSONMethodCodec()),
          (call) async {
            if (call.method == 'vault_fill_window') {
              // Focus moves in a microtask; the compositor waits for it.
              await Future<void>.microtask(() {});
              hadKeyboard = windowFocus.hasFocus;
            }
            return await answer(call);
          },
        );
    // The first of the application's is selected.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(compositor.call('vault_fill_window'), {
      'provider': 'fake',
      'windowId': _window,
      'account': '1',
      // What the accounts were listed for: checked again for a Web page.
      'app': 'app://alpha',
    });
    expect(hadKeyboard, isTrue);
    expect(shown(), isFalse);
    expect(find.text('alice'), findsNothing);
  });

  testWidgets('found by search offer to add the application to their entry', (
    tester,
  ) async {
    await show(tester);
    await tester.tap(find.text('fake'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'car');
    await tester.pumpAndSettle();
    expect(find.text('carol'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(compositor.call('vault_fill_window')['account'], '3');
    // Below the tile's tab, in the shell's notifications.
    final channel = windowNotificationChannel(_tile);
    final notice = providers.read(notificationChannelProvider(channel)).single;
    expect(notice.dbusNotification.summary, 'Add Alpha to “Other”?');
    expect(
      notice.dbusNotification.body,
      'Its account will be offered in this application.',
    );
    providers
        .read(systemNotificationManagerProvider.notifier)
        .act(notice.id, 'add');
    await tester.pumpAndSettle();
    final saved = compositor.call('vault_save')['entry']! as Map;
    expect(saved['urls'], ['app://alpha']);
    expect(providers.read(notificationChannelProvider(channel)), isEmpty);
  });

  testWidgets('without an account offer to create one, typed once saved', (
    tester,
  ) async {
    compositor.accounts = [];
    await show(tester);
    await tester.tap(find.text('fake'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create a login'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Alpha'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('userName')), 'dan');
    await tester.enterText(find.byKey(const ValueKey('password')), 'p4ss');
    await tester.pump();
    await tester.tap(find.text('Save and fill'));
    await tester.pumpAndSettle();
    final entry =
        compositor.call('vault_save')['entry']! as Map<Object?, Object?>;
    expect(entry['urls'], ['app://alpha']);
    expect(compositor.call('vault_fill_window')['account'], '9');
    expect(shown(), isFalse);
  });

  testWidgets('say why a login stopped, and take the keyboard back', (
    tester,
  ) async {
    await show(tester);
    compositor.fillError = 'focus_left';
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      find.text('The window lost the keyboard: the login may be typed in part'),
      findsOneWidget,
    );
    expect(shown(), isTrue);
    expect(windowFocus.hasFocus, isFalse);
  });

  testWidgets('of an application without a desktop file ask nothing', (
    tester,
  ) async {
    await show(tester, appId: 'unknown-bin');
    expect(compositor.methods, isNot(contains('vault_window_accounts')));
    // Nothing below the vault; browsed, its logins are searched.
    expect(find.text('alice'), findsNothing);
    await tester.tap(find.text('fake'));
    await tester.pumpAndSettle();
    expect(find.text('alice'), findsOneWidget);
    // Not created for it: it has no address.
    expect(find.text('Create a login'), findsNothing);
  });

  testWidgets('close on Escape, giving the window the keyboard back', (
    tester,
  ) async {
    await show(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(shown(), isFalse);
    expect(windowFocus.hasFocus, isTrue);
    expect(compositor.methods, isNot(contains('vault_fill_window')));
  });
}
