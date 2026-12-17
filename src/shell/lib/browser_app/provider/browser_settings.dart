import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_bookmark.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_permissions.dart';
import 'package:shell/settings/provider/settings_properties.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';
import 'package:shell/theme/provider/theme.dart';

part 'browser_settings.g.dart';

const browserSearchEnginePath = 'browser.searchEngine';
const browserBookmarksPath = 'browser.bookmarks';
const browserCookiesPath = 'browser.cookies';
const browserBlockAdsPath = 'browser.blockAds';
const browserAskDownloadLocationPath = 'browser.askDownloadLocation';

/// Which cookies the Browser's pages accept (`browser.cookies`).
enum BrowserCookiePolicy {
  all,

  /// Not those of the other sites a page loads from (trackers, mostly): the
  /// default.
  noThirdParty,
  none;

  /// The policy named [name]; the default for anything else.
  static BrowserCookiePolicy byName(Object? name) => values.firstWhere(
    (policy) => policy.name == name,
    orElse: () => noThirdParty,
  );
}

/// Which cookies the Browser's pages accept.
@riverpod
BrowserCookiePolicy browserCookiePolicy(Ref ref) => BrowserCookiePolicy.byName(
  ref.watch(jsonValueByPathProvider(browserCookiesPath)),
);

/// Whether the Browser blocks ads and trackers (uBlock Origin Lite's lists).
@riverpod
bool browserBlockAds(Ref ref) =>
    ref.watch(jsonValueByPathProvider(browserBlockAdsPath)) != false;

/// Whether every download asks where to save it.
@riverpod
bool browserAskDownloadLocation(Ref ref) =>
    ref.watch(jsonValueByPathProvider(browserAskDownloadLocationPath)) == true;

/// The Browser's settings that its pages follow, as the compositor takes
/// them (`browser_configure`): with the shell's look, which is always dark
/// (`themeMode` in `monitor.dart`): the pages are told so, and a page's
/// window shows the shell's surface, the color of its tile, until the page
/// draws.
@riverpod
Map<String, Object> browserPageSettings(Ref ref) {
  final surface = ref.watch(veshellThemeProvider).$2.colorScheme.surface;
  return {
    'cookies': ref.watch(browserCookiePolicyProvider).name,
    'blockAds': ref.watch(browserBlockAdsProvider),
    'askDownloadLocation': ref.watch(browserAskDownloadLocationProvider),
    'dark': true,
    'background': browserCssColor(surface),
    'permissions': ref.watch(browserPermissionsProvider).sites,
  };
}

/// [color] as CSS writes it (`#rrggbb`), its opacity left out.
String browserCssColor(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// The engine the Browser searches with.
@riverpod
BrowserSearchEngine browserSearchEngine(Ref ref) => BrowserSearchEngine.byName(
  ref.watch(jsonValueByPathProvider(browserSearchEnginePath)),
);

/// The address [text] typed in the Browser goes to, searched with the chosen
/// engine when it is not an address; empty when there is nothing to go to.
String browserUrlForTyped(WidgetRef ref, String text) =>
    browserUrlFor(text, engine: ref.read(browserSearchEngineProvider));

/// Persists the engine the Browser searches with.
void setBrowserSearchEngine(WidgetRef ref, BrowserSearchEngine engine) => ref
    .read(settingsPropertiesProvider.notifier)
    .updateProperty(browserSearchEnginePath, engine.name);

/// Persists the pages kept for later, in their order.
void setBrowserBookmarks(WidgetRef ref, List<BrowserBookmark> bookmarks) =>
    saveBrowserBookmarks(
      ref.read(settingsPropertiesProvider.notifier),
      bookmarks,
    );

/// Persists the pages kept for later, in their order, through [settings]:
/// for an action that outlives its widget (a menu entry).
void saveBrowserBookmarks(
  SettingsProperties settings,
  List<BrowserBookmark> bookmarks,
) => settings.updateProperty(browserBookmarksPath, [
  for (final bookmark in bookmarks) bookmark.toJson(),
]);

/// The pages kept for later, in their order; what is not a bookmark is left
/// out.
@riverpod
List<BrowserBookmark> browserBookmarks(Ref ref) {
  final value = ref.watch(jsonValueByPathProvider(browserBookmarksPath));
  if (value is! List) {
    return const [];
  }
  return [for (final json in value) ?BrowserBookmark.fromJson(json)];
}
