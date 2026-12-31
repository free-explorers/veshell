import 'dart:io';

import 'package:collection/collection.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/application/provider/app_drawer_desktop_entries.dart';
import 'package:shell/application/provider/app_launch_history.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/file_explorer/provider/gtk_bookmarks.dart';
import 'package:shell/launcher/model/launcher_filter.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/launcher/model/launcher_search.dart';
import 'package:shell/native_app/model/display_path.dart';

part 'launcher_items.g.dart';

/// What the launcher lists, in one alphabetical order: the applications, the
/// pages bookmarked in Web and the folders bookmarked in Files.
///
/// Web is not one of them: the search and the bookmarks open its pages.
///
/// An [IList], here and below: equal to the last one, it rebuilds no grid.
@riverpod
IList<LauncherItem> launcherItems(Ref ref) {
  // What is not read yet joins the others as it comes.
  final applications =
      ref.watch(appDrawerDesktopEntriesProvider).value ??
      const <LocalizedDesktopEntry>[];
  final folders = ref.watch(gtkBookmarkedFoldersProvider).value ?? const [];
  final home = Platform.environment['HOME'];
  final items = [
    for (final entry in applications)
      if (entry.desktopEntry.id != BrowserApplication.id)
        LauncherApplication(entry),
    ...ref.watch(_launcherSitesProvider),
    for (final folder in folders)
      LauncherFolder(
        folder,
        address: homeRelativePath(folder.path, home: home),
      ),
  ];
  // The same page or folder may be bookmarked twice: the first one counts.
  final seen = <String>{};
  return items
      .where((item) => seen.add(item.id))
      .sorted((a, b) => compareLauncherNames(a.name, b.name))
      .lock;
}

/// The pages bookmarked, each with its icons, or its site's.
@riverpod
IList<LauncherSite> _launcherSites(Ref ref) {
  final bookmarks = ref.watch(browserBookmarksProvider);
  final visited = ref.watch(browserVisitedPagesStateProvider);
  return [
    for (final bookmark in bookmarks)
      if (bookmark.favicon.isNotEmpty && bookmark.icon.isNotEmpty)
        LauncherSite(bookmark, favicon: bookmark.favicon, icon: bookmark.icon)
      else if (visited.iconsOf(bookmark.url) case (:final favicon, :final icon))
        LauncherSite(
          bookmark,
          favicon: bookmark.favicon.isNotEmpty ? bookmark.favicon : favicon,
          icon: bookmark.icon.isNotEmpty ? bookmark.icon : icon,
        ),
  ].lock;
}

/// The grid's items through [filter].
@riverpod
IList<LauncherItem> launcherGridItems(Ref ref, LauncherFilter filter) => ref
    .watch(launcherItemsProvider)
    .where((item) => filter.lists(item))
    .toIList();

/// How much each of the launcher's items is used, as of when it last changed:
/// between uses the weights all fade at the same rate, so the order holds.
///
/// A page counts its visits, wherever it was opened from; a bookmarked one,
/// its launches or its visits, whichever weigh more (a launch is a visit
/// too).
@riverpod
double Function(LauncherItem item) launcherScores(Ref ref) {
  final history = ref.watch(appLaunchHistoryStateProvider);
  final visited = ref.watch(browserVisitedPagesStateProvider);
  final now = DateTime.now();
  return (item) => switch (item) {
    LauncherPage(:final page) => page.scoreAt(now),
    LauncherSite(:final bookmark) => [
      history.scoreOf(item.id, now),
      visited.pageOf(bookmark.url)?.scoreAt(now) ?? 0,
    ].max,
    _ => history.scoreOf(item.id, now),
  };
}

/// The items of the launcher used so far, most used first.
@riverpod
IList<LauncherItem> launcherFrequentItems(Ref ref) {
  final scoreOf = ref.watch(launcherScoresProvider);
  return ref
      .watch(launcherItemsProvider)
      .where((item) => scoreOf(item) > 0)
      .sortedBy<num>((item) => -scoreOf(item))
      .lock;
}

/// What the search looks into: the launcher's items, and, [withVisitedPages],
/// the pages visited that are not bookmarked. Kept from one key typed to the
/// next: there may be thousands.
@riverpod
List<SearchedLauncherItem> _searchedLauncherItems(
  Ref ref, {
  required bool withVisitedPages,
}) {
  final items = ref.watch(launcherItemsProvider);
  final searched = [for (final item in items) SearchedLauncherItem(item)];
  if (withVisitedPages) {
    final bookmarked = {
      for (final item in items)
        if (item is LauncherSite) browserPageKey(item.bookmark.url),
    };
    final visited = ref.watch(browserVisitedPagesStateProvider).pages;
    for (final page in visited.values) {
      if (!bookmarked.contains(page.url)) {
        searched.add(SearchedLauncherItem(LauncherPage(page)));
      }
    }
  }
  return searched;
}

/// What the search [query] offers, in order: the address it is, what matches
/// it (see [searchLauncherItems]), and searching it in Web, always last.
/// Nothing for an empty search.
///
/// A visited page that is bookmarked shows once, as the bookmark. None shows
/// without [withVisitedPages] (the next tile is private).
@riverpod
List<LauncherItem> launcherResults(
  Ref ref,
  String query, {
  bool withVisitedPages = true,
}) {
  final text = query.trim();
  if (text.isEmpty) {
    return const [];
  }
  final address = browserAddressFor(text);
  return [
    if (address != null) LauncherAddress(address),
    ...searchLauncherItems(
      ref.watch(
        _searchedLauncherItemsProvider(withVisitedPages: withVisitedPages),
      ),
      text,
      scoreOf: ref.watch(launcherScoresProvider),
    ),
    LauncherWebSearch(text, ref.watch(browserSearchEngineProvider)),
  ];
}
