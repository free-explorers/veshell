import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/native_applications.dart';

void main() {
  group('browserUrlFor', () {
    test('keeps an address with a scheme', () {
      expect(browserUrlFor('https://example.com/a'), 'https://example.com/a');
      expect(browserUrlFor('about:blank'), 'about:blank');
      expect(browserUrlFor('file:///tmp/a.html'), 'file:///tmp/a.html');
    });

    test('puts https before a host', () {
      expect(browserUrlFor('example.com'), 'https://example.com');
      expect(
        browserUrlFor(' wpewebkit.org/about '),
        'https://wpewebkit.org/about',
      );
      expect(browserUrlFor('192.168.1.1'), 'https://192.168.1.1');
      expect(browserUrlFor('example.com:8080/x'), 'https://example.com:8080/x');
      expect(browserUrlFor('printer:631'), 'https://printer:631');
    });

    test('puts http before localhost', () {
      expect(browserUrlFor('localhost:3000'), 'http://localhost:3000');
      expect(browserUrlFor('localhost'), 'http://localhost');
    });

    test('searches anything else', () {
      expect(
        browserUrlFor('wpe webkit'),
        '${BrowserSearchEngine.duckduckgo.searchUrl}wpe+webkit',
      );
      expect(
        browserUrlFor('veshell'),
        '${BrowserSearchEngine.duckduckgo.searchUrl}veshell',
      );
      expect(
        browserUrlFor('a & b.c'),
        '${BrowserSearchEngine.duckduckgo.searchUrl}a+%26+b.c',
      );
    });

    test('loads nothing for nothing', () {
      expect(browserUrlFor('   '), '');
    });

    test('searches with the chosen engine', () {
      expect(
        browserUrlFor('a b', engine: BrowserSearchEngine.google),
        'https://www.google.com/search?q=a+b',
      );
      expect(BrowserSearchEngine.byName('qwant'), BrowserSearchEngine.qwant);
      expect(
        BrowserSearchEngine.byName('nope'),
        BrowserSearchEngine.duckduckgo,
      );
    });
  });

  group('browser tile title', () {
    test('is the page title', () {
      expect(
        _title(const BrowserNativeState(url: 'https://a.org/', title: 'A')),
        'A',
      );
    });

    test('is the address without its scheme while untitled', () {
      expect(_title(const BrowserNativeState(url: 'https://a.org/')), 'a.org');
      expect(
        _title(const BrowserNativeState(url: 'http://a.org/b/')),
        'a.org/b/',
      );
    });
  });

  test('a browser tile persists its state', () {
    const state = BrowserNativeState(url: 'https://a.org', title: 'A');
    const converter = NativeStateConverter();
    expect(converter.fromJson(converter.toJson(state)), state);
    expect(nativeApplicationOf(state), isA<BrowserApplication>());
    expect(
      nativeApplicationForAppId('veshell.browser'),
      isA<BrowserApplication>(),
    );
  });

  test('a saved page keeps its icon across restarts', () {
    const state = BrowserNativeState(
      url: 'https://a.org',
      title: 'A',
      favicon: '/cache/veshell/favicons/0123.png',
    );
    const converter = NativeStateConverter();
    expect(converter.fromJson(converter.toJson(state)), state);
  });

  group('browserFaviconDataFor', () {
    const previous = BrowserPage(uri: 'https://a.org/one', faviconData: 'A');

    test("keeps a private page's icon on the same host only", () {
      expect(
        browserFaviconDataFor(
          page: const BrowserPage(uri: 'https://a.org/two'),
          previous: previous,
        ),
        'A',
      );
      expect(
        browserFaviconDataFor(
          page: const BrowserPage(uri: 'https://b.org/'),
          previous: previous,
        ),
        isEmpty,
      );
    });

    test('drops it once the page is private no more', () {
      expect(
        browserFaviconDataFor(
          page: const BrowserPage(uri: 'https://a.org/one', favicon: '/a.png'),
          previous: previous,
        ),
        isEmpty,
      );
    });
  });

  group('browserFaviconFor', () {
    const previous = BrowserNativeState(
      url: 'https://a.org/one',
      favicon: '/a.png',
    );

    test("takes the page's own icon", () {
      expect(
        browserFaviconFor(
          page: const BrowserPage(uri: 'https://b.org/', favicon: '/b.png'),
          previous: previous,
        ),
        '/b.png',
      );
    });

    test('keeps the icon on the same host until the new one comes', () {
      expect(
        browserFaviconFor(
          page: const BrowserPage(uri: 'https://a.org/two'),
          previous: previous,
        ),
        '/a.png',
      );
    });

    test('drops it on another host', () {
      expect(
        browserFaviconFor(
          page: const BrowserPage(uri: 'https://b.org/'),
          previous: previous,
        ),
        '',
      );
    });
  });

  group('browserIconFor', () {
    const previous = BrowserNativeState(
      url: 'https://a.org/one',
      icon: '/a.svg',
    );

    test("takes the page's own large icon", () {
      expect(
        browserIconFor(
          page: const BrowserPage(uri: 'https://a.org/two', icon: '/b.png'),
          previous: previous,
        ),
        '/b.png',
      );
    });

    test('keeps it on the same host until the new one comes', () {
      expect(
        browserIconFor(
          page: const BrowserPage(uri: 'https://a.org/two'),
          previous: previous,
        ),
        '/a.svg',
      );
    });

    test('drops it on another host', () {
      expect(
        browserIconFor(
          page: const BrowserPage(uri: 'https://b.org/'),
          previous: previous,
        ),
        '',
      );
    });
  });

  group('browserSearchOf', () {
    test('reads the engine and the words of a results page', () {
      final search = browserSearchOf(
        'https://duckduckgo.com/?q=wayland+protocol&ia=web',
      );
      expect(search?.engine, BrowserSearchEngine.duckduckgo);
      expect(search?.query, 'wayland protocol');
      expect(
        browserSearchOf('https://www.google.com/search?q=flutter')?.engine,
        BrowserSearchEngine.google,
      );
    });

    test('is a search with every engine it makes one with', () {
      for (final engine in BrowserSearchEngine.values) {
        final url = browserUrlFor('two words', engine: engine);
        expect(browserSearchOf(url), (engine: engine, query: 'two words'));
      }
    });

    test('is no search on other pages', () {
      expect(browserSearchOf('https://duckduckgo.com/'), isNull);
      expect(browserSearchOf('https://duckduckgo.com/?q='), isNull);
      expect(browserSearchOf('https://example.com/search?q=a'), isNull);
      expect(browserSearchOf('https://www.google.com/maps?q=a'), isNull);
    });
  });
}

String _title(BrowserNativeState state) => const BrowserApplication().title(
  state,
  lookupAppLocalizations(const Locale('en')),
);
