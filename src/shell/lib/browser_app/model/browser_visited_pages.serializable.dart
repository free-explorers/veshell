import 'package:collection/collection.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/shared/util/frecency.dart';

part 'browser_visited_pages.serializable.freezed.dart';
part 'browser_visited_pages.serializable.g.dart';

/// How long a page is remembered after its last visit.
const browserVisitedPageLifetime = Duration(days: 90);

/// The most pages remembered at once: the least visited give way.
const _maxRemembered = 2000;

/// The longest address remembered: past it, an address carries data (a
/// sign-in's answer), it does not name a page.
const _maxAddressLength = 2048;

/// A page visited in Web, not private: how often and how lately.
@freezed
abstract class BrowserVisitedPage with _$BrowserVisitedPage {
  const factory BrowserVisitedPage({
    /// As [browserPageKey] writes it.
    required String url,

    /// The visits' weight as of [lastVisit]: each visit adds one, and the
    /// total halves every [frecencyHalfLife].
    required double score,
    required DateTime lastVisit,
    @Default(1) int visits,
    @Default('') String title,

    /// Its icon (a PNG in the user's cache), if it had one.
    @Default('') String favicon,

    /// Its large icon (an SVG or a large PNG in the user's cache), if it
    /// names one.
    @Default('') String icon,
  }) = _BrowserVisitedPage;
  const BrowserVisitedPage._();

  factory BrowserVisitedPage.fromJson(Map<String, dynamic> json) =>
      _$BrowserVisitedPageFromJson(json);

  /// What names it: its title, else its address.
  String get label => title.isNotEmpty ? title : browserDisplayUrl(url);

  /// The weight as of [now].
  double scoreAt(DateTime now) => frecencyAt(score, since: lastVisit, now: now);
}

/// The pages visited, by address, as a browser's history: the launcher's
/// search offers them (`browser_visited_pages`).
@freezed
abstract class BrowserVisitedPages with _$BrowserVisitedPages {
  const factory BrowserVisitedPages({
    @Default(IMapConst<String, BrowserVisitedPage>({}))
    IMap<String, BrowserVisitedPage> pages,
  }) = _BrowserVisitedPages;
  const BrowserVisitedPages._();

  factory BrowserVisitedPages.fromJson(Map<String, dynamic> json) =>
      _$BrowserVisitedPagesFromJson(json);

  /// The page [url] is, if it was visited.
  BrowserVisitedPage? pageOf(String url) {
    final key = browserPageKey(url);
    return key == null ? null : pages[key];
  }

  /// What [url]'s site looks like: its own page's icons if it was visited,
  /// else those of the page of its site visited last that has one.
  ({String favicon, String icon}) iconsOf(String url) {
    final own = pageOf(url);
    if (own != null && own.favicon.isNotEmpty) {
      return (favicon: own.favicon, icon: own.icon);
    }
    final key = browserPageKey(url);
    if (key == null) {
      return (favicon: '', icon: '');
    }
    final site = '${Uri.parse(key).origin}/';
    BrowserVisitedPage? latest;
    for (final page in pages.values) {
      if (page.favicon.isNotEmpty &&
          page.url.startsWith(site) &&
          (latest == null || page.lastVisit.isAfter(latest.lastVisit))) {
        latest = page;
      }
    }
    return (favicon: latest?.favicon ?? '', icon: latest?.icon ?? '');
  }

  /// After a visit of [url] at [now]; the pages not visited for
  /// [browserVisitedPageLifetime] are dropped. [title], [favicon] and [icon]
  /// replace what was known when not empty.
  BrowserVisitedPages withVisit(
    String url, {
    required DateTime now,
    String title = '',
    String favicon = '',
    String icon = '',
  }) {
    final key = browserPageKey(url);
    if (key == null || key.length > _maxAddressLength) {
      return this;
    }
    final before = pages[key];
    final visited = BrowserVisitedPage(
      url: key,
      title: title.isNotEmpty ? title : before?.title ?? '',
      favicon: favicon.isNotEmpty ? favicon : before?.favicon ?? '',
      icon: icon.isNotEmpty ? icon : before?.icon ?? '',
      visits: (before?.visits ?? 0) + 1,
      score: (before?.scoreAt(now) ?? 0) + 1,
      lastVisit: now,
    );
    var kept = [
      for (final page in pages.values)
        if (page.url != key && _isRemembered(page, now)) page,
    ];
    if (kept.length >= _maxRemembered) {
      kept = kept
          .sortedBy<num>((page) => -page.scoreAt(now))
          .take(_maxRemembered - 1)
          .toList();
    }
    return BrowserVisitedPages(
      pages: {key: visited, for (final page in kept) page.url: page}.lock,
    );
  }

  /// With what [url]'s page is called and looks like, without a visit; itself
  /// if nothing changed.
  BrowserVisitedPages withDetails(
    String url, {
    String title = '',
    String favicon = '',
    String icon = '',
  }) {
    final before = pageOf(url);
    if (before == null) {
      return this;
    }
    final after = before.copyWith(
      title: title.isNotEmpty ? title : before.title,
      favicon: favicon.isNotEmpty ? favicon : before.favicon,
      icon: icon.isNotEmpty ? icon : before.icon,
    );
    return after == before
        ? this
        : copyWith(pages: pages.add(before.url, after));
  }

  /// Without the page at [url].
  BrowserVisitedPages without(String url) =>
      copyWith(pages: pages.remove(browserPageKey(url) ?? url));

  /// Without the pages not visited for [browserVisitedPageLifetime].
  BrowserVisitedPages since(DateTime now) =>
      pages.values.every((page) => _isRemembered(page, now))
      ? this
      : copyWith(
          pages: pages.removeWhere((_, page) => !_isRemembered(page, now)),
        );

  static bool _isRemembered(BrowserVisitedPage page, DateTime now) =>
      now.difference(page.lastVisit) < browserVisitedPageLifetime;
}
