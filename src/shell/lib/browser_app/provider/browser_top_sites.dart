import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_top_sites.serializable.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';

part 'browser_top_sites.g.dart';

/// How many top sites a new page offers.
const browserTopSiteCount = 8;

/// The sites visited in Web pages that are not private, with how often and
/// how lately: a new page offers the most visited.
@Riverpod(keepAlive: true)
@JsonPersist()
class BrowserTopSitesState extends _$BrowserTopSitesState {
  String get persistKey => 'browser_top_sites';

  @override
  BrowserTopSites build() {
    // The storage is loaded before the shell's UI; without it (a widget test)
    // the sites simply start empty and are not saved.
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
    return stateOrNull ?? const BrowserTopSites();
  }

  /// Records a visit of [url] now.
  void visit(
    String url, {
    String name = '',
    String favicon = '',
    String icon = '',
  }) => state = state.withVisit(
    url,
    now: DateTime.now(),
    name: name,
    favicon: favicon,
    icon: icon,
  );

  /// What [url]'s site is called and looks like, learnt after its visit.
  void learn(
    String url, {
    String name = '',
    String favicon = '',
    String icon = '',
  }) {
    final after = state.withDetails(
      url,
      name: name,
      favicon: favicon,
      icon: icon,
    );
    if (!identical(after, state)) {
      state = after;
    }
  }

  /// Forgets [origin]'s site.
  void forget(String origin) => state = state.without(origin);
}

/// The sites a new page offers, most visited first.
///
/// Ranked when the sites change: between visits the weights all fade at the
/// same rate, so the order holds.
@riverpod
List<BrowserSite> browserTopSites(Ref ref) => ref
    .watch(browserTopSitesStateProvider)
    .ranked(DateTime.now())
    .take(browserTopSiteCount)
    .toList();
