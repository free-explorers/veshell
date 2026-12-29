import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/browser_app/model/browser_visited_pages.serializable.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/util/file.dart';

void main() {
  final start = DateTime.utc(2026);
  const none = BrowserVisitedPages();

  test('a page is counted once, however its address is written', () {
    final visited = none
        .withVisit('https://example.org', now: start, title: 'Example')
        .withVisit('https://me:secret@example.org/', now: start);
    final page = visited.pages.values.single;
    expect(page.url, 'https://example.org/');
    expect(page.visits, 2);
    expect(page.scoreAt(start), 2);
    // Known already, not said again.
    expect(page.title, 'Example');
  });

  test('only pages of the web are kept', () {
    expect(none.withVisit('about:blank', now: start), none);
    expect(none.withVisit('file:///tmp/a.html', now: start), none);
    expect(none.withVisit('https://a.org/${'x' * 3000}', now: start), none);
  });

  test('a page is forgotten 90 days after its last visit', () {
    final visited = none.withVisit('https://old.org/', now: start);
    final before = start.add(const Duration(days: 89));
    final after = start.add(const Duration(days: 90));
    expect(visited.since(before).pages, hasLength(1));
    expect(visited.since(after).pages, isEmpty);
    expect(visited.withVisit('https://new.org/', now: after).pages.keys, [
      'https://new.org/',
    ]);
  });

  test('a site has the icon of its page visited last', () {
    final visited = none
        .withVisit('https://a.org/1', now: start, favicon: 'one.png')
        .withVisit(
          'https://a.org/2',
          now: start.add(const Duration(days: 1)),
          favicon: 'two.png',
        )
        .withVisit('https://a.org.evil/', now: start, favicon: 'evil.png');
    expect(visited.iconsOf('https://a.org/3').favicon, 'two.png');
    expect(visited.iconsOf('https://a.org/1').favicon, 'one.png');
    expect(visited.iconsOf('http://a.org/').favicon, '');
  });

  test('learning a title counts no visit', () {
    final visited = none.withVisit('https://a.org/', now: start);
    final learnt = visited.withDetails('https://a.org/', title: 'A');
    expect(learnt.pages.values.single.title, 'A');
    expect(learnt.pages.values.single.visits, 1);
    expect(learnt.withDetails('https://a.org/', title: 'A'), same(learnt));
    expect(learnt.without('https://a.org').pages, isEmpty);
  });

  test('round-trips through JSON', () {
    final visited = none.withVisit('https://a.org/', now: start, title: 'A');
    expect(BrowserVisitedPages.fromJson(visited.toJson()), visited);
  });

  test('takes over the sites kept before, once', () async {
    final directory = Directory.systemTemp.createTempSync('visited_pages');
    addTearDown(() => directory.deleteSync(recursive: true));
    final topSites = File('${directory.path}/browser_top_sites.json')
      ..writeAsStringSync(
        jsonEncode({
          'sites': {
            'https://a.org': {
              'origin': 'https://a.org',
              'score': 3.5,
              'lastVisit': DateTime.now().toIso8601String(),
              'name': 'A site',
              'favicon': '/tmp/a.png',
            },
          },
        }),
      );

    Future<BrowserVisitedPages> read(
      void Function(BrowserVisitedPagesState pages) act,
    ) async {
      final container = ProviderContainer(
        overrides: [persistenceDirectoryProvider.overrideWithValue(directory)],
      );
      await container.read(persistentStorageStateProvider.future);
      final visited = container.read(browserVisitedPagesStateProvider);
      act(container.read(browserVisitedPagesStateProvider.notifier));
      await flushPendingWrites();
      container.dispose();
      return visited;
    }

    final first = await read((pages) {});
    expect(first.pages.values.single.url, 'https://a.org/');
    expect(first.pages.values.single.title, 'A site');
    expect(topSites.existsSync(), isFalse);

    // Kept under its own name from then on.
    final second = await read((pages) => pages.clear());
    expect(second.pages.values.single.title, 'A site');
    expect((await read((_) {})).pages, isEmpty);
  });
}
