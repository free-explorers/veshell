import 'package:flutter/foundation.dart';
import 'package:shell/browser_app/model/browser_url.dart';

/// A page kept for later, one of the launcher's items
/// (`browser.bookmarks`).
@immutable
class BrowserBookmark {
  const BrowserBookmark({
    required this.url,
    this.title = '',
    this.favicon = '',
    this.icon = '',
  });

  /// [json] as stored, or `null` when it is not a bookmark.
  static BrowserBookmark? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final url = json['url'];
    if (url is! String || url.isEmpty) {
      return null;
    }
    final title = json['title'];
    final favicon = json['favicon'];
    final icon = json['icon'];
    return BrowserBookmark(
      url: url,
      title: title is String ? title : '',
      favicon: favicon is String ? favicon : '',
      icon: icon is String ? icon : '',
    );
  }

  final String url;

  /// The page's title when it was kept; its address names it without one.
  final String title;

  /// The page's icon (a PNG in the user's cache), if it had one.
  final String favicon;

  /// The page's large icon (an SVG or a large PNG in the user's cache), if it
  /// had one.
  final String icon;

  /// What names the bookmark: its title, else its address.
  String get label => title.isNotEmpty ? title : browserDisplayUrl(url);

  /// Whether it is the page at [url], however either address is written.
  bool isPageAt(String url) =>
      (browserPageKey(this.url) ?? this.url) == (browserPageKey(url) ?? url);

  /// The same page, named [title]; by its address when empty.
  BrowserBookmark renamed(String title) =>
      BrowserBookmark(url: url, title: title, favicon: favicon, icon: icon);

  Map<String, Object> toJson() => {
    'url': url,
    if (title.isNotEmpty) 'title': title,
    if (favicon.isNotEmpty) 'favicon': favicon,
    if (icon.isNotEmpty) 'icon': icon,
  };

  @override
  bool operator ==(Object other) =>
      other is BrowserBookmark &&
      other.url == url &&
      other.title == title &&
      other.favicon == favicon &&
      other.icon == icon;

  @override
  int get hashCode => Object.hash(url, title, favicon, icon);
}
