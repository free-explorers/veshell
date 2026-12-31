import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/browser_app/model/browser_visited_pages.serializable.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/default_applications/provider/default_applications.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/widget/vault_account_icon.dart';

/// The sites visited: example.org, with its icon at [_Sites.favicon].
class _Sites extends BrowserVisitedPagesState {
  static String favicon = '';

  @override
  BrowserVisitedPages build() => const BrowserVisitedPages().withVisit(
    'https://example.org/',
    now: DateTime(2026),
    favicon: favicon,
  );
}

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('vault_account_icon');
    addTearDown(() => directory.deleteSync(recursive: true));
    // Any bytes: only whether the file is there is asked.
    _Sites.favicon = (File(
      '${directory.path}/icon.png',
    )..writeAsBytesSync([0])).path;
  });

  Future<void> show(WidgetTester tester, String url) => tester.pumpWidget(
    ProviderScope(
      overrides: [
        browserVisitedPagesStateProvider.overrideWith(_Sites.new),
        // As the settings say without a choice of the user's.
        defaultApplicationIdProvider.overrideWith((ref, role) => role.nativeId),
      ],
      child: MaterialApp(
        home: VaultAccountIcon(
          VaultAccount(id: '1', title: 'Example', userName: 'alice', url: url),
        ),
      ),
    ),
  );

  Finder accountIcon() => find.byWidgetPredicate(
    (widget) => widget is ShellIcon && widget.icon == MdiIcons.accountKey,
  );

  testWidgets("an application's account has its icon", (tester) async {
    await show(tester, 'app://org.example.Mail');
    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppIconById && widget.id == 'org.example.Mail',
      ),
      findsOneWidget,
    );
  });

  testWidgets("a site's account has its icon once visited", (tester) async {
    await show(tester, 'https://example.org/login');
    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppIconByPath && widget.path == _Sites.favicon,
      ),
      findsOneWidget,
    );
    expect(accountIcon(), findsNothing);
  });

  Finder browserIcon() => find.byWidgetPredicate(
    (widget) => widget is AppIconById && widget.id == 'veshell.browser',
  );

  testWidgets("another site's account has the default browser's icon", (
    tester,
  ) async {
    await show(tester, 'https://other.org/');
    expect(browserIcon(), findsOneWidget);
    // Its icon's file gone from the cache.
    File(_Sites.favicon).deleteSync();
    await show(tester, 'https://example.org/login');
    expect(browserIcon(), findsOneWidget);
  });

  testWidgets("any other account has an account's icon", (tester) async {
    await show(tester, '');
    expect(accountIcon(), findsOneWidget);
    await show(tester, 'ssh://example.org');
    expect(accountIcon(), findsOneWidget);
    expect(browserIcon(), findsNothing);
  });
}
