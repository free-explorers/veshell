import 'package:flutter/foundation.dart' show immutable;
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:shell/browser_app/model/browser_bookmark.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/model/browser_visited_pages.serializable.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/launcher/model/launcher_filter.dart';
import 'package:shell/native_app/model/native_state.dart';

/// What the tiled launcher opens in a new tile (see
/// `docs/specifications/application_launcher.md`).
@immutable
sealed class LauncherItem {
  const LauncherItem();

  /// What tells it from the others, also in the launch history: the desktop
  /// file ID of an application, a prefixed address or path otherwise.
  String get id;

  /// What names it.
  String get name;

  /// Where it leads, written short: an address, a folder.
  String get address => '';

  /// What the tile opens on; none for an installed application, launched by
  /// its desktop entry.
  NativeState? get nativeState;

  /// Whether the grid lists it through [filter].
  bool isListedBy(LauncherFilter filter) => false;

  @override
  bool operator ==(Object other) =>
      other is LauncherItem &&
      other.runtimeType == runtimeType &&
      other.id == id &&
      other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

/// An application, installed or the shell's own.
final class LauncherApplication extends LauncherItem {
  const LauncherApplication(this.entry);

  final LocalizedDesktopEntry entry;

  @override
  String get id => entry.desktopEntry.id ?? '';

  @override
  String get name => entry.entries[DesktopEntryKey.name.string] ?? '';

  /// What else it is found by.
  List<String> get keywords =>
      entry.entries[DesktopEntryKey.keywords.string]?.getStringList() ??
      const [];

  @override
  NativeState? get nativeState => null;

  @override
  bool isListedBy(LauncherFilter filter) => switch (filter) {
    LauncherFilter.all || LauncherFilter.applications => true,
    LauncherFilter.sites || LauncherFilter.folders => false,
  };

  @override
  bool operator ==(Object other) =>
      other is LauncherApplication && identical(other.entry, entry);

  @override
  int get hashCode => identityHashCode(entry);
}

/// A bookmark: the user can rename and remove it.
sealed class LauncherBookmark extends LauncherItem {
  const LauncherBookmark();
}

/// A page kept in Web (`browser.bookmarks`).
final class LauncherSite extends LauncherBookmark {
  const LauncherSite(this.bookmark, {this.favicon = '', this.icon = ''});

  final BrowserBookmark bookmark;

  /// Its icons, its site's when the bookmark has none.
  final String favicon;
  final String icon;

  static String idOf(String url) => 'site:${browserPageKey(url) ?? url}';

  @override
  String get id => idOf(bookmark.url);

  @override
  String get name => bookmark.label;

  @override
  String get address => browserDisplayUrl(bookmark.url);

  @override
  NativeState get nativeState => BrowserNativeState(
    url: bookmark.url,
    title: bookmark.title,
    favicon: favicon,
    icon: icon,
  );

  @override
  bool isListedBy(LauncherFilter filter) => switch (filter) {
    LauncherFilter.all || LauncherFilter.sites => true,
    LauncherFilter.applications || LauncherFilter.folders => false,
  };

  @override
  bool operator ==(Object other) =>
      other is LauncherSite &&
      other.bookmark == bookmark &&
      other.favicon == favicon &&
      other.icon == icon;

  @override
  int get hashCode => Object.hash(bookmark, favicon, icon);
}

/// A folder bookmarked in Files (`gtk-3.0/bookmarks`).
final class LauncherFolder extends LauncherBookmark {
  const LauncherFolder(this.place, {this.address = ''});

  final FilesPlace place;

  /// Its path, the home directory written `~`.
  @override
  final String address;

  @override
  String get id => 'folder:${place.path}';

  @override
  String get name => place.name;

  @override
  NativeState get nativeState => FilesNativeState(path: place.path);

  @override
  bool isListedBy(LauncherFilter filter) => switch (filter) {
    LauncherFilter.all || LauncherFilter.folders => true,
    LauncherFilter.applications || LauncherFilter.sites => false,
  };
}

/// A page visited in Web, which only the search offers.
final class LauncherPage extends LauncherItem {
  const LauncherPage(this.page);

  final BrowserVisitedPage page;

  @override
  String get id => 'page:${page.url}';

  @override
  String get name => page.label;

  @override
  String get address => browserDisplayUrl(page.url);

  @override
  NativeState get nativeState => BrowserNativeState(
    url: page.url,
    title: page.title,
    favicon: page.favicon,
    icon: page.icon,
  );
}

/// The address typed in the search.
final class LauncherAddress extends LauncherItem {
  const LauncherAddress(this.url);

  final String url;

  @override
  String get id => 'address:$url';

  @override
  String get name => browserDisplayUrl(url);

  @override
  NativeState get nativeState => BrowserNativeState(url: url);
}

/// The words typed, searched in Web.
final class LauncherWebSearch extends LauncherItem {
  const LauncherWebSearch(this.query, this.engine);

  final String query;
  final BrowserSearchEngine engine;

  @override
  String get id => 'search:${engine.name}:$query';

  @override
  String get name => query;

  @override
  NativeState get nativeState =>
      BrowserNativeState(url: browserSearchUrl(query, engine));
}
