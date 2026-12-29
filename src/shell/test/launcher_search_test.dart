import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:shell/browser_app/model/browser_bookmark.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/launcher/model/launcher_search.dart';

LauncherItem _app(String name, {String keywords = ''}) => LauncherApplication(
  LocalizedDesktopEntry(
    desktopEntry: DesktopEntry(entries: const {}, id: name),
    entries: {
      DesktopEntryKey.name.string: name,
      if (keywords.isNotEmpty) DesktopEntryKey.keywords.string: keywords,
    },
  ),
);

LauncherItem _site(String title, String url) =>
    LauncherSite(BrowserBookmark(url: url, title: title));

void main() {
  final items = [
    _app('Files', keywords: 'folder;manager;'),
    _app('Firefox', keywords: 'web;browser;'),
    _app('LibreOffice Writer'),
    _site('Repository', 'https://www.github.com/PapyElGringo'),
    _site('Web files', 'https://docs.example.org/fi'),
  ];

  List<String> search(
    String query, {
    Map<String, double> scores = const {},
    int limit = 7,
  }) => [
    for (final item in searchLauncherItems(
      items,
      query,
      scoreOf: (item) => scores[item.name] ?? 0,
      limit: limit,
    ))
      item.name,
  ];

  test('what starts with the search comes first, the most used leading', () {
    expect(search('fi'), ['Files', 'Firefox', 'Web files']);
    expect(search('fi', scores: {'Firefox': 1, 'Web files': 9}), [
      'Firefox',
      'Files',
      'Web files',
    ]);
    expect(search('fi', limit: 1), ['Files']);
  });

  test('an address is matched with or without its scheme and www', () {
    for (final query in [
      'git',
      'github.com/papy',
      'www.git',
      'https://github.com',
      'https://www.github',
    ]) {
      expect(search(query), ['Repository'], reason: query);
    }
    expect(search('example'), ['Web files']);
    expect(search('xample'), isEmpty);
  });

  test('every word of the search starts a word', () {
    expect(search('writ libre'), ['LibreOffice Writer']);
    expect(search('writ fire'), isEmpty);
    expect(search('  '), isEmpty);
  });

  test("an application's keywords come last", () {
    expect(search('web'), ['Web files', 'Firefox']);
  });

  group('the parts matched', () {
    List<String> bold(String text, String query) => [
      for (final range in matchedLauncherRanges(text, query))
        range.textInside(text),
    ];

    test('are the start of each word', () {
      expect(bold('LibreOffice Writer', 'writ libre'), ['Libre', 'Writ']);
      expect(bold('docs.flutter.dev/testing', 'FLUTTER.dev'), ['flutter.dev']);
    });

    test('are the longest', () {
      expect(bold('Firefox', 'f fire'), ['Fire']);
    });

    test('are none for no match', () {
      expect(bold('Firefox', ''), isEmpty);
      expect(bold('Firefox', 'browser'), isEmpty);
    });
  });
}
