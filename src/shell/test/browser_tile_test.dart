import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/l10n/l10n.dart';

void main() {
  group('a Web tile', () {
    const web = BrowserApplication();
    final l10n = lookupAppLocalizations(const Locale('en'));

    test('opens on a new page, named after the application', () {
      final state = web.initialState(home: '/home/user');

      expect(state.url, isEmpty);
      expect(web.title(state, l10n), l10n.browser);
    });

    test('a private page closes to a new private page', () {
      const page = BrowserNativeState(url: 'https://a.org', private: true);

      expect(
        web.stateAfterClose(page),
        const BrowserNativeState(private: true),
      );
      // Named by nothing it shows.
      expect(web.title(page, l10n), l10n.browser);
    });

    test('a tile saved before the exception blocks ads', () {
      expect(web.stateFromJson({'url': 'https://a.org'}).blockAds, isTrue);
    });

    test('a page keeps its address when it closes', () {
      const page = BrowserNativeState(url: 'https://a.org', title: 'A');

      expect(web.stateAfterClose(page), page);
      expect(web.title(page, l10n), 'A');
    });
  });
}
