import 'dart:async';
import 'dart:convert';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_visited_pages.serializable.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';

part 'browser_visited_pages.g.dart';

/// What was kept before the pages visited: the sites, by origin.
const _topSitesKey = 'browser_top_sites';

/// The pages visited in Web, private ones aside, with how often and how
/// lately: the launcher's search offers them.
@Riverpod(keepAlive: true)
@JsonPersist()
class BrowserVisitedPagesState extends _$BrowserVisitedPagesState {
  String get persistKey => 'browser_visited_pages';

  @override
  BrowserVisitedPages build() {
    // The storage is loaded before the shell's UI; without it (a widget test)
    // the pages simply start empty and are not saved.
    final storage = ref.watch(persistentStorageStateProvider).value;
    if (storage != null) {
      persist(
        storage,
        key: persistKey,
        options: const StorageOptions(
          cacheTime: StorageCacheTime.unsafe_forever,
        ),
      );
    }
    final now = DateTime.now();
    final kept = stateOrNull?.since(now);
    final topSites = storage?.read(_topSitesKey)?.data;
    if (topSites == null) {
      return kept ?? const BrowserVisitedPages();
    }
    // Taken over once, then gone: they too say where the user went.
    unawaited(storage!.delete(_topSitesKey));
    return kept ?? _pagesOfTopSites(topSites).since(now);
  }

  /// Records a visit of [url] now.
  void visit(
    String url, {
    String title = '',
    String favicon = '',
    String icon = '',
  }) => state = state.withVisit(
    url,
    now: DateTime.now(),
    title: title,
    favicon: favicon,
    icon: icon,
  );

  /// What [url]'s page is called and looks like, learnt after its visit.
  void learn(
    String url, {
    String title = '',
    String favicon = '',
    String icon = '',
  }) {
    final after = state.withDetails(
      url,
      title: title,
      favicon: favicon,
      icon: icon,
    );
    if (!identical(after, state)) {
      state = after;
    }
  }

  /// Forgets the page at [url].
  void forget(String url) => state = state.without(url);

  /// Forgets every page.
  void clear() => state = const BrowserVisitedPages();
}

/// The home pages of the sites in [json], as the shell kept them before the
/// pages visited: `{sites: {origin: {origin, score, lastVisit, name, …}}}`.
BrowserVisitedPages _pagesOfTopSites(String json) {
  try {
    final sites = (jsonDecode(json) as Map)['sites'] as Map;
    return BrowserVisitedPages(
      pages: {
        for (final site in sites.values.cast<Map<String, dynamic>>())
          '${site['origin']}/': BrowserVisitedPage.fromJson({
            'url': '${site['origin']}/',
            'title': site['name'] ?? '',
            'score': site['score'],
            'lastVisit': site['lastVisit'],
            'favicon': site['favicon'] ?? '',
            'icon': site['icon'] ?? '',
          }),
      }.lock,
    );
    // Whatever is wrong with them, they are only a convenience.
  } on Object {
    return const BrowserVisitedPages();
  }
}
