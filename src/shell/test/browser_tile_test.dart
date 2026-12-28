import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/util/normalizing_svg_file_loader.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/widget/browser_site_icon.dart';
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

    test('a tile takes no third-party cookies unless it was allowed to', () {
      final saved = web.stateFromJson({'url': 'https://a.org'});
      expect(saved.thirdPartyCookies, isFalse);

      final allowed = saved.copyWith(thirdPartyCookies: true);
      expect(web.stateFromJson(allowed.toJson()), allowed);
      expect(web.stateAfterClose(allowed), allowed);
      expect(
        web.stateAfterClose(allowed.copyWith(private: true)),
        const BrowserNativeState(private: true),
      );
    });

    test('a page keeps its address when it closes', () {
      const page = BrowserNativeState(url: 'https://a.org', title: 'A');

      expect(web.stateAfterClose(page), page);
      expect(web.title(page, l10n), 'A');
    });
  });

  testWidgets('a site icon in SVG takes its stylesheet into account', (
    tester,
  ) async {
    // openfront.io's icon colours its shapes by class: read without its
    // stylesheet, they all fill black over its black background.
    final directory = Directory.systemTemp.createTempSync('site-icon-test');
    addTearDown(() => directory.deleteSync(recursive: true));
    final icon = File('${directory.path}/icon.svg')
      ..writeAsStringSync(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2 2"> '
        '<style>.ship { fill: #0084d1; }</style> '
        '<rect class="ship" width="1" height="1"/></svg>',
      );
    await tester.pumpWidget(
      MaterialApp(
        home: BrowserSiteIcon(icon: icon.path, favicon: '', size: 64),
      ),
    );

    final picture = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(picture.bytesLoader, isA<NormalizingSvgFileLoader>());
  });
}
