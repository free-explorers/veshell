import 'dart:async';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_asks.dart';
import 'package:shell/browser_app/provider/browser_downloads.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/browser_app/provider/browser_media.dart';
import 'package:shell/browser_app/provider/browser_notifications.dart';
import 'package:shell/browser_app/provider/browser_opened_pages.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/widget/browser_app.dart';
import 'package:shell/browser_app/widget/browser_block_ads_menu_item.dart';
import 'package:shell/browser_app/widget/browser_third_party_cookies_menu_item.dart';
import 'package:shell/browser_app/widget/browser_bookmark_menu_item.dart';
import 'package:shell/browser_app/widget/browser_downloads_button.dart';
import 'package:shell/browser_app/widget/browser_permissions_menu_item.dart';
import 'package:shell/browser_app/widget/browser_placeholder.dart';
import 'package:shell/browser_app/widget/browser_save_page_menu_item.dart';
import 'package:shell/browser_app/widget/browser_tab_address_entry.dart';
import 'package:shell/browser_app/widget/browser_tab_logins.dart';
import 'package:shell/browser_app/widget/browser_tab_navigation.dart';
import 'package:shell/browser_app/widget/browser_visited_pages_setting.dart';
import 'package:shell/browser_app/widget/search_engine_icon.dart';
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/settings/model/setting_group.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/settings/widget/expandable_search_result.dart';
import 'package:shell/settings/widget/primitive/setting_property_choice_editor.dart';
import 'package:shell/shared/mpris/model/mpris_player.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// Web, the shell's browser (see `docs/specifications/browser.md`). Its pages
/// are windows of a helper process, which come to their tiles.
class BrowserApplication extends NativeApplication<BrowserNativeState> {
  const BrowserApplication();

  static const id = 'veshell.browser';

  @override
  String get appId => id;

  @override
  String name(AppLocalizations l10n) => l10n.browser;

  @override
  String keywords(AppLocalizations l10n) => l10n.browserAppKeywords;

  @override
  String get categories => 'Network;WebBrowser;';

  @override
  String get iconName => 'veshell-browser';

  @override
  String get iconAsset => 'assets/native-app-web.svg';

  @override
  SettingGroup settings(AppLocalizations l10n) => SettingGroup(
    name: l10n.browser,
    description: null,
    icon: MdiIcons.web,
    children: {
      'searchEngine': SettingProperty<String>(
        name: l10n.browserSearchEngine,
        description: l10n.browserSearchEngineDescription,
        buildSearchResult: (context, path, property) =>
            ExpandableSearchResult<String>(
              path: path,
              property: property,
              buildValue: (context, value, {required isExpanded}) =>
                  SettingPropertyChoiceValue(
                    path: path,
                    choices: _searchEngines,
                    defaultValue: _defaultSearchEngine,
                    label: _searchEngineLabel,
                  ),
              buildEditor: (context, {required isExpanded}) =>
                  SettingPropertyChoiceEditor(
                    path: path,
                    property: property,
                    choices: _searchEngines,
                    defaultValue: _defaultSearchEngine,
                    label: _searchEngineLabel,
                    leading: (choice) => SearchEngineIcon(
                      engine: BrowserSearchEngine.byName(choice),
                    ),
                  ),
            ),
      ),
      'blockAds': SettingProperty<bool>(
        name: l10n.browserBlockAds,
        description: l10n.browserBlockAdsDescription,
      ),
      'askDownloadLocation': SettingProperty<bool>(
        name: l10n.browserAskDownloadLocation,
        description: l10n.browserAskDownloadLocationDescription,
      ),
      'cookies': SettingProperty<String>(
        name: l10n.browserCookies,
        description: l10n.browserCookiesDescription,
        buildSearchResult: (context, path, property) =>
            ExpandableSearchResult<String>(
              path: path,
              property: property,
              buildValue: (context, value, {required isExpanded}) =>
                  SettingPropertyChoiceValue(
                    path: path,
                    choices: _cookiePolicies,
                    defaultValue: _defaultCookiePolicy,
                    label: _cookiePolicyLabel,
                  ),
              buildEditor: (context, {required isExpanded}) =>
                  SettingPropertyChoiceEditor(
                    path: path,
                    property: property,
                    choices: _cookiePolicies,
                    defaultValue: _defaultCookiePolicy,
                    label: _cookiePolicyLabel,
                  ),
            ),
      ),
      'visitedPages': SettingProperty<bool>(
        name: l10n.browserVisitedPages,
        description: l10n.browserVisitedPagesDescription,
        buildSearchResult: (context, path, property) =>
            BrowserVisitedPagesSetting(
              title: property.name,
              description: property.description,
            ),
      ),
    },
  );

  @override
  String get stateKey => 'browser';

  @override
  BrowserNativeState stateFromJson(Map<String, dynamic> json) =>
      BrowserNativeState.fromJson(json);

  /// A new page.
  @override
  BrowserNativeState initialState({required String home}) =>
      const BrowserNativeState();

  @override
  DefaultApplication get defaultFor => DefaultApplication.webBrowser;

  /// A page of the web, or one kept as a file. Nothing else: no other
  /// application runs a script or reads the browser's own pages this way.
  @override
  Future<BrowserNativeState?> stateForUri(
    Uri uri, {
    bool select = false,
  }) async => switch (uri.scheme) {
    'http' ||
    'https' when uri.host.isNotEmpty => BrowserNativeState(url: '$uri'),
    'file' when uri.host.isEmpty => BrowserNativeState(url: '$uri'),
    _ => null,
  };

  /// A page by its title, else its address without the scheme; a new page,
  /// and a private one, by nothing it shows: the application's name.
  @override
  String title(
    BrowserNativeState state,
    AppLocalizations l10n, {
    String? home,
  }) => switch (state) {
    BrowserNativeState(private: true) => l10n.browser,
    BrowserNativeState(:final title) when title.isNotEmpty => title,
    BrowserNativeState(:final url) when url.isNotEmpty => browserDisplayUrl(
      url,
    ),
    _ => l10n.browser,
  };

  /// The new page, or the page's crash screen; a page's own window
  /// otherwise.
  @override
  Widget buildContent(NativeTile tile, BrowserNativeState state) => BrowserApp(
    windowId: tile.windowId,
    state: state,
    focusNode: tile.focusNode,
    isMirror: tile.isMirror,
  );

  /// A page with an address, until its window comes; one whose helper went
  /// away shows its crash screen at once.
  @override
  bool waitsForWindow(
    WidgetRef ref,
    ApplicationTileId windowId,
    BrowserNativeState state,
  ) =>
      state.url.isNotEmpty &&
      !(ref.watch(
            browserPageStateProvider(
              windowId,
            ).select((page) => page?.hasCrashed),
          ) ??
          false);

  @override
  Widget wrapWindow(NativeTile tile, BrowserNativeState state, Widget window) =>
      BrowserWindowView(
        windowId: tile.windowId,
        state: state,
        focusNode: tile.focusNode,
        child: window,
      );

  /// The page's icon while its file is there (the cache it lives in may
  /// have been cleared); a private page shows that it is.
  @override
  Widget? icon(BrowserNativeState state, {String? title}) {
    if (_hasFavicon(state)) {
      return AppIconByPath(path: state.favicon, title: title);
    }
    if (state.private) {
      return LayoutBuilder(
        builder: (context, constraints) => ShellIcon(
          MdiIcons.incognito,
          size: constraints.biggest.shortestSide.isFinite
              ? constraints.biggest.shortestSide
              : null,
          color: Theme.of(context).colorScheme.primary,
        ),
      );
    }
    return null;
  }

  static bool _hasFavicon(BrowserNativeState state) =>
      state.favicon.isNotEmpty && File(state.favicon).existsSync();

  @override
  String? iconKey(BrowserNativeState state) =>
      _hasFavicon(state) ? state.favicon : (state.private ? 'private' : null);

  /// A page to resume: its icon, its title and its address; the private
  /// switch.
  @override
  NativePlaceholder placeholder(
    BuildContext context,
    WidgetRef ref,
    ApplicationTileId windowId,
    BrowserNativeState state, {
    required Widget tileIcon,
  }) => NativePlaceholder(
    icon: state.url.isEmpty
        ? null
        : BrowserPageIcon(state: state, fallback: tileIcon),
    title: state.url.isEmpty ? null : browserPageTitle(state),
    actions: [
      BrowserPrivateToggle(
        private: state.private,
        onChanged: (private) => ref
            .read(applicationTileStateProvider(windowId).notifier)
            .setPrivate(private: private),
      ),
    ],
    input: (maxWidth) => BrowserAddressInput(
      windowId: windowId,
      state: state,
      maxWidth: maxWidth,
    ),
  );

  /// A page loading rings the icon with its progress.
  @override
  TabProgress? progress(WidgetRef ref, ApplicationTileId windowId) => ref.watch(
    browserPageStateProvider(windowId).select(
      (page) => switch (page) {
        BrowserPage(isLoading: true, :final progress) => (
          value: progress > 0 ? progress : null,
        ),
        _ => null,
      },
    ),
  );

  /// The selected tab of an open page navigates it instead of naming it, and
  /// its icon opens the address entry, attached below the tab. A page's
  /// tab is as wide as its buttons need, whatever it shows.
  @override
  NativeTab tab(
    WidgetRef ref,
    ApplicationTileId windowId,
    BrowserNativeState state, {
    required bool isSelected,
    required bool isOpen,
    required bool hasWindow,
  }) => NativeTab(
    onIconTap: isSelected && isOpen && hasWindow
        ? () =>
              ref.read(browserAddressEntryProvider(windowId).notifier).toggle()
        : null,
    label: isSelected && isOpen && state.url.isNotEmpty
        ? BrowserTabNavigation(windowId: windowId)
        : null,
    labelWidth: state.url.isEmpty ? null : BrowserTabNavigation.width,
    action:
        isSelected &&
            (ref.watch(
                  browserDownloadsProvider.select(
                    (downloads) => downloads.containsKey(windowId),
                  ),
                ) ||
                ref.watch(browserLoginSiteProvider(windowId)).isNotEmpty)
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              BrowserLoginButton(windowId: windowId),
              BrowserDownloadsButton(windowId: windowId),
            ],
          )
        : null,
    wrap: (tab) => BrowserEndedDownloadNotice(
      windowId: windowId,
      child: BrowserTabAnchor(windowId: windowId, child: tab),
    ),
  );

  /// The address entry and the accounts to fill a login with, below the tab.
  @override
  Widget? overlay(NativeTile tile, BrowserNativeState state) => Stack(
    children: [
      BrowserTabAddressEntry(windowId: tile.windowId),
      BrowserTabLogins(windowId: tile.windowId),
    ],
  );

  /// The login its page shows, the page as a bookmark and as a file, whether
  /// the tile blocks ads and takes third-party cookies, and what its site was
  /// allowed.
  @override
  List<Widget> menuItems(
    ApplicationTileId windowId,
    BrowserNativeState state,
  ) => [
    BrowserFillLoginMenuItem(windowId: windowId),
    BrowserBookmarkMenuItem(windowId: windowId),
    BrowserSavePageMenuItem(windowId: windowId),
    BrowserBlockAdsMenuItem(windowId: windowId),
    BrowserThirdPartyCookiesMenuItem(windowId: windowId),
    BrowserPermissionsMenuItem(windowId: windowId),
  ];

  /// A tile left closes its address entry and its accounts: they do not wait
  /// for the tile to be selected again.
  @override
  void onDeselected(WidgetRef ref, ApplicationTileId windowId) {
    ref.read(browserAddressEntryProvider(windowId).notifier).hide();
    ref.read(browserLoginListProvider(windowId).notifier).hide();
  }

  /// The page's login, announced or not, as its tab menu opens it.
  @override
  bool fillLogin(WidgetRef ref, ApplicationTileId windowId) {
    if (ref.read(browserLoginSiteProvider(windowId)).isEmpty) {
      return false;
    }
    ref.read(browserLoginListProvider(windowId).notifier).show();
    return true;
  }

  /// The site of the page, for its accounts to be typed in when the page's
  /// script found no login in it: one a vault may have accounts for
  /// (`https`, `http` for `localhost`).
  @override
  String? loginSite(WidgetRef ref, ApplicationTileId windowId) {
    final uri = Uri.tryParse(
      ref.watch(
            browserPageStateProvider(windowId).select((page) => page?.uri),
          ) ??
          '',
    );
    final isSite =
        uri != null &&
        uri.host.isNotEmpty &&
        (uri.isScheme('https') ||
            uri.isScheme('http') && uri.host == 'localhost');
    return isSite ? uri.origin : null;
  }

  /// The pages follow the Web settings: the compositor keeps them for the
  /// helper. What they ask, notify and play reaches the shell whether their
  /// tile is shown or not.
  @override
  void start(WidgetRef ref) => ref
    ..listenManual(
      browserPageSettingsProvider,
      (_, settings) => unawaited(BrowserPages.configure(settings)),
      fireImmediately: true,
    )
    ..listenManual(browserAsksProvider, (_, _) {})
    ..listenManual(browserNotificationsProvider, (_, _) {})
    ..listenManual(browserDownloadsProvider, (_, _) {})
    ..listenManual(browserMediaProvider, (_, _) {})
    ..listenManual(browserOpenedPagesProvider, (_, _) {});

  @override
  ApplicationTileId? tileOfPlayer(WidgetRef ref, MprisPlayer player) =>
      ref.watch(browserMediaProvider.select((tiles) => tiles[player.busName]));

  /// The page lives in the helper process: its window and web process go
  /// with the tile.
  @override
  void onClose(Ref ref, ApplicationTileId windowId, BrowserNativeState state) {
    unawaited(BrowserPages.close(windowId));
    if (state.private) {
      ref.read(browserDownloadsProvider.notifier).forget(windowId);
    }
  }

  @override
  BrowserNativeState withPrivacy(
    BrowserNativeState state, {
    required bool private,
  }) => state.copyWith(private: private);

  /// A page loads again: the user is asked first.
  @override
  bool asksPrivacy(
    ProviderContainer container,
    ApplicationTileId windowId,
    BrowserNativeState state,
  ) {
    if (state.url.isEmpty) {
      return false;
    }
    container.read(browserPrivacyQuestionProvider(windowId).notifier).ask();
    return true;
  }

  /// The page loads again in the other session; the pages it went back and
  /// forward to, and the tile's own session, go as it becomes private.
  @override
  void onPrivacyChanged(
    Ref ref,
    ApplicationTileId windowId,
    BrowserNativeState state, {
    required bool private,
  }) => unawaited(BrowserPages.setPrivate(windowId, private: private));

  /// The pages it went back and forward to, and the list of what they
  /// downloaded.
  @override
  void onRemove(Ref ref, ApplicationTileId windowId) {
    unawaited(BrowserPages.forget(windowId));
    ref.read(browserDownloadsProvider.notifier).forget(windowId);
  }

  @override
  void closeOrphanWindow(ApplicationTileId owner) =>
      unawaited(BrowserPages.close(owner));
}

final List<String> _searchEngines = [
  for (final engine in BrowserSearchEngine.values) engine.name,
];
final String _defaultSearchEngine = BrowserSearchEngine.byName(null).name;

String _searchEngineLabel(AppLocalizations l10n, String choice) =>
    BrowserSearchEngine.byName(choice).label;

final List<String> _cookiePolicies = [
  for (final policy in BrowserCookiePolicy.values) policy.name,
];
final String _defaultCookiePolicy = BrowserCookiePolicy.byName(null).name;

String _cookiePolicyLabel(AppLocalizations l10n, String choice) =>
    switch (BrowserCookiePolicy.byName(choice)) {
      BrowserCookiePolicy.all => l10n.browserCookiesAll,
      BrowserCookiePolicy.noThirdParty => l10n.browserCookiesNoThirdParty,
      BrowserCookiePolicy.none => l10n.browserCookiesNone,
    };
