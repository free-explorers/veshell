import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'browser_top_sites.serializable.freezed.dart';
part 'browser_top_sites.serializable.g.dart';

/// How long a visit takes to weigh half as much ("frecency" half-life).
const browserSiteHalfLife = Duration(days: 14);

/// Below this weight a site is forgotten: a single visit fades out after
/// about two months without another.
const _forgottenScore = 0.05;

/// The most sites remembered at once.
const _maxRemembered = 64;

/// A site visited in a Web page that is not private: how often and how
/// lately, with what names it.
@freezed
abstract class BrowserSite with _$BrowserSite {
  const factory BrowserSite({
    /// `scheme://host[:port]`.
    required String origin,

    /// The visits' weight as of [lastVisit]: each visit adds one, and the
    /// total halves every [browserSiteHalfLife].
    required double score,
    required DateTime lastVisit,

    /// What the site calls itself (`og:site_name`, or its home page's
    /// title); empty if unknown.
    @Default('') String name,

    /// Its icon (a PNG in the user's cache), if it had one.
    @Default('') String favicon,

    /// Its large icon (an SVG or a large PNG in the user's cache), if it
    /// names one.
    @Default('') String icon,
  }) = _BrowserSite;
  const BrowserSite._();

  factory BrowserSite.fromJson(Map<String, dynamic> json) =>
      _$BrowserSiteFromJson(json);

  /// Its home page, which a top site opens.
  String get url => '$origin/';

  /// Its name, or its host without `www.`.
  String get label {
    if (name.isNotEmpty) {
      return name;
    }
    final host = Uri.tryParse(origin)?.host ?? origin;
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  /// The weight as of [now].
  double scoreAt(DateTime now) {
    final elapsed = now.difference(lastVisit);
    if (elapsed <= Duration.zero) {
      return score;
    }
    return score *
        math.pow(
          0.5,
          elapsed.inMilliseconds / browserSiteHalfLife.inMilliseconds,
        );
  }
}

/// The sites visited, by origin, with their frecency: the new page offers
/// the most visited (`browser_top_sites`).
@freezed
abstract class BrowserTopSites with _$BrowserTopSites {
  const factory BrowserTopSites({
    @Default(IMapConst<String, BrowserSite>({}))
    IMap<String, BrowserSite> sites,
  }) = _BrowserTopSites;
  const BrowserTopSites._();

  factory BrowserTopSites.fromJson(Map<String, dynamic> json) =>
      _$BrowserTopSitesFromJson(json);

  /// The origin of [url], if it is a web page's (`http`, `https`).
  static String? originOf(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.isScheme('http') || uri.isScheme('https')) ||
        uri.host.isEmpty) {
      return null;
    }
    return uri.origin;
  }

  /// The site of [url], if it was visited.
  BrowserSite? siteOf(String url) {
    final origin = originOf(url);
    return origin == null ? null : sites[origin];
  }

  /// After a visit of [url] at [now]; the sites that faded out are dropped.
  /// [name], [favicon] and [icon] replace what was known when not empty.
  BrowserTopSites withVisit(
    String url, {
    required DateTime now,
    String name = '',
    String favicon = '',
    String icon = '',
  }) {
    final origin = originOf(url);
    if (origin == null) {
      return this;
    }
    final before = sites[origin];
    final visited = BrowserSite(
      origin: origin,
      name: name.isNotEmpty ? name : before?.name ?? '',
      favicon: favicon.isNotEmpty ? favicon : before?.favicon ?? '',
      icon: icon.isNotEmpty ? icon : before?.icon ?? '',
      score: (before?.scoreAt(now) ?? 0) + 1,
      lastVisit: now,
    );
    final kept = sites.values
        .where(
          (site) =>
              site.origin != origin && site.scoreAt(now) >= _forgottenScore,
        )
        .sortedBy<num>((site) => -site.scoreAt(now))
        .take(_maxRemembered - 1);
    return BrowserTopSites(
      sites: {origin: visited, for (final site in kept) site.origin: site}.lock,
    );
  }

  /// With what [url]'s site is called and looks like, without a visit;
  /// itself if nothing changed.
  BrowserTopSites withDetails(
    String url, {
    String name = '',
    String favicon = '',
    String icon = '',
  }) {
    final origin = originOf(url);
    final before = origin == null ? null : sites[origin];
    if (before == null) {
      return this;
    }
    final after = before.copyWith(
      name: name.isNotEmpty ? name : before.name,
      favicon: favicon.isNotEmpty ? favicon : before.favicon,
      icon: icon.isNotEmpty ? icon : before.icon,
    );
    return after == before
        ? this
        : copyWith(sites: sites.add(before.origin, after));
  }

  /// Without [origin]'s site.
  BrowserTopSites without(String origin) =>
      copyWith(sites: sites.remove(origin));

  /// The sites, most visited first, as of [now].
  List<BrowserSite> ranked(DateTime now) =>
      sites.values.sortedBy<num>((site) => -site.scoreAt(now)).toList();
}
