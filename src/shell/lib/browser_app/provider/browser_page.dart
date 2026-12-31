import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/selected_dialog_for_window.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'browser_page.g.dart';

/// The compositor's requests about the Browser's pages, each named by its
/// tile (`src/embedder/browser/`).
abstract final class BrowserPages {
  static const _channel = MethodChannel('platform', JSONMethodCodec());

  /// Opens [tile]'s page on [url]: its window comes to the tile.
  ///
  /// The window opens at [size], the tile's, when it is known and finite: it
  /// never shows at a size of its own first.
  static Future<void> open(
    ApplicationTileId tile,
    String url, {
    bool private = false,
    bool blockAds = true,
    bool thirdPartyCookies = false,
    Size? size,
  }) => _channel.invokeMethod<void>('browser_open', {
    'tileId': tile.uuid,
    'url': url,
    'private': private,
    'blockAds': blockAds,
    'thirdPartyCookies': thirdPartyCookies,
    if (size != null && size.isFinite && !size.isEmpty) ...{
      'width': size.width,
      'height': size.height,
    },
  });

  static Future<void> load(ApplicationTileId tile, String url) => _channel
      .invokeMethod<void>('browser_load', {'tileId': tile.uuid, 'url': url});

  /// Whether the accounts are [shown] below the login field of [tile]'s page:
  /// its script then gives them the arrows, Enter and Escape.
  static Future<void> loginList(
    ApplicationTileId tile, {
    required bool shown,
  }) => _channel.invokeMethod<void>('browser_login_list', {
    'tileId': tile.uuid,
    'shown': shown,
  });

  static Future<void> back(ApplicationTileId tile) => _navigate(tile, 'back');

  static Future<void> forward(ApplicationTileId tile) =>
      _navigate(tile, 'forward');

  static Future<void> reload(ApplicationTileId tile) =>
      _navigate(tile, 'reload');

  /// Saves what the page shows in the user's downloads.
  static Future<void> save(ApplicationTileId tile) => _navigate(tile, 'save');

  static Future<void> _navigate(ApplicationTileId tile, String action) =>
      _channel.invokeMethod<void>('browser_navigate', {
        'tileId': tile.uuid,
        'action': action,
      });

  /// Whether [tile]'s page blocks ads, while the setting is on: an open one
  /// loads again to follow, a closed one is told as it opens.
  static Future<void> blockAds(
    ApplicationTileId tile, {
    required bool blockAds,
  }) => _channel.invokeMethod<void>('browser_block_ads', {
    'tileId': tile.uuid,
    'blockAds': blockAds,
  });

  /// Whether [tile]'s page takes third-party cookies, while the setting
  /// refuses them: an open one is made again to follow, a closed one is told as
  /// it opens.
  static Future<void> thirdPartyCookies(
    ApplicationTileId tile, {
    required bool allowed,
  }) => _channel.invokeMethod<void>('browser_third_party_cookies', {
    'tileId': tile.uuid,
    'thirdPartyCookies': allowed,
  });

  /// Whether [tile] is private: an open page is made again in the session it
  /// goes with; what was kept of a tile that becomes private is removed.
  static Future<void> setPrivate(
    ApplicationTileId tile, {
    required bool private,
  }) => _channel.invokeMethod<void>('browser_private', {
    'tileId': tile.uuid,
    'private': private,
  });

  /// Closes [tile]'s page: its window, web view and web process go.
  static Future<void> close(ApplicationTileId tile) =>
      _channel.invokeMethod<void>('browser_close', {'tileId': tile.uuid});

  /// Answers what a page asked under [id].
  static Future<void> answer(int id, BrowserAnswer answer) =>
      _channel.invokeMethod<void>('browser_answer', {
        'id': id,
        'answer': answer.toJson(),
      });

  /// The user [opened] a page's notification [id], or closed it.
  static Future<void> notification(int id, {required bool opened}) => _channel
      .invokeMethod<void>('browser_notification', {'id': id, 'opened': opened});

  /// Cancels the download [id].
  static Future<void> cancelDownload(String id) =>
      _channel.invokeMethod<void>('browser_cancel_download', {'id': id});

  /// Forgets what is kept of [tile]'s page while it is closed: the pages it
  /// goes back and forward to.
  static Future<void> forget(ApplicationTileId tile) =>
      _channel.invokeMethod<void>('browser_forget', {'tileId': tile.uuid});

  /// The shell's Browser settings, which the pages follow: the compositor
  /// keeps them for the helper's next start.
  /// [settings] as `browserPageSettingsProvider` gives them.
  static Future<void> configure(Map<String, Object> settings) =>
      _channel.invokeMethod<void>('browser_configure', settings);
}

/// What the page of Browser tile [windowId] reports, while the tile is shown
/// or its page was opened unseen ([openUnseen]).
///
/// Its address and title are written to the tile as they change, so the
/// tile reopens on them.
@riverpod
class BrowserPageState extends _$BrowserPageState {
  /// The address last counted as a visit.
  String? _visited;

  /// Held while a page opened unseen, or over another tile, is open: nothing
  /// may show its tab, yet its title and icon must reach it.
  KeepAliveLink? _unseenLink;

  @override
  BrowserPage? build(ApplicationTileId windowId) {
    // Its tab leaves the screen with the tile it is shown over.
    if (ref.read(hostedTilesProvider.notifier).hostOf(windowId) != null) {
      _unseenLink = ref.keepAlive();
    }
    // The page closed (its tile closed): it reports nothing more.
    ref.listen(
      applicationTileStateProvider(
        windowId,
      ).select((window) => window.native?.isOpen ?? false),
      (_, isOpen) {
        if (!isOpen) {
          _unseenLink?.close();
          _unseenLink = null;
        }
      },
    );
    final subscription = ref.watch(browserEventsProvider).listen((event) {
      if (event case BrowserPageChangedMessage(
        :final tileId,
        :final page,
      ) when tileId == windowId.uuid) {
        _apply(page);
      }
      if (event case BrowserNewTileRequestedMessage(
        :final tileId,
        :final url,
      ) when tileId == windowId.uuid) {
        unawaited(_openNextTo(url));
      }
    });
    ref.onDispose(subscription.cancel);
    return null;
  }

  void _apply(BrowserPage page) {
    state = page.copyWith(
      faviconData: browserFaviconDataFor(page: page, previous: state),
    );
    if (page.uri.isEmpty || page.uri == 'about:blank') {
      return;
    }
    final notifier = ref.read(applicationTileStateProvider(windowId).notifier);
    final previous = ref
        .read(applicationTileStateProvider(windowId))
        .native
        ?.state;
    if (previous is! BrowserNativeState) {
      return;
    }
    // A private page writes nothing down: the tile keeps the address it
    // opened on, until it closes.
    if (previous.private) {
      return;
    }
    if (!page.isLoading) {
      _recordVisit(page);
    }
    // While a page loads, what it says of itself is not known yet: the
    // previous page's stays if it is the same address (a reload).
    final keepMeta = page.isLoading && page.uri == previous.url;
    notifier.updateNativeState(
      previous.copyWith(
        url: page.uri,
        title: page.title,
        favicon: browserFaviconFor(page: page, previous: previous),
        icon: browserIconFor(page: page, previous: previous),
        siteName: keepMeta ? previous.siteName : page.siteName,
        description: keepMeta ? previous.description : page.description,
        excerpt: keepMeta ? previous.excerpt : page.excerpt,
      ),
    );
  }

  /// Counts a loaded page as visited (once per address in a row), and learns
  /// its title and icons as they come.
  void _recordVisit(BrowserPage page) {
    final pages = ref.read(browserVisitedPagesStateProvider.notifier);
    if (page.uri != _visited) {
      _visited = page.uri;
      pages.visit(
        page.uri,
        title: page.title,
        favicon: page.favicon,
        icon: page.icon,
      );
    } else {
      pages.learn(
        page.uri,
        title: page.title,
        favicon: page.favicon,
        icon: page.icon,
      );
    }
  }

  /// Forgets the page reported before (a new one is opening).
  void reset() => state = null;

  /// Opens the tile's page on [url] before its tile is shown: it loads, and its
  /// title and icon come, meanwhile. It opens at [size], that of the page it
  /// comes from ([browserWindowSizeProvider]): their tiles are as large.
  void openUnseen(String url, {required bool private, required Size? size}) {
    _unseenLink ??= ref.keepAlive();
    unawaited(BrowserPages.open(windowId, url, private: private, size: size));
  }

  /// Opens [url] in a new Browser tile right after this one, in its
  /// workspace, without taking the selection: as a browser opens a link in a
  /// background tab, it loads at once. A private page's opens private.
  ///
  /// Shown over another tile, the page opens it there too, in the next tab.
  Future<void> _openNextTo(String url) async {
    final hostedTiles = ref.read(hostedTilesProvider.notifier);
    final host = hostedTiles.hostOf(windowId);
    final workspaceId = ref.read(windowWorkspaceMapProvider).get(windowId);
    if (workspaceId == null && host == null) {
      return;
    }
    final private = ref.read(applicationTileStateProvider(windowId)).private;
    // Read now: the page may be gone once its tile is made.
    final size = ref.read(browserWindowSizeProvider(windowId));
    final nativeState = BrowserNativeState(url: url);
    final ApplicationTileId tile;
    if (workspaceId == null) {
      keepDialogAreaSelection(ref, host!);
      tile = hostedTiles.open(nativeState, host: host);
    } else {
      tile = ref
          .read(windowManagerProvider.notifier)
          .createNativeWindow(nativeState, private: private);
      final workspace = ref.read(workspaceStateProvider(workspaceId).notifier);
      final before = ref.read(workspaceStateProvider(workspaceId));
      final index = before.applicationTiles.indexOf(windowId) + 1;
      await workspace.insertWindow(tile, index);
      // Inserted before the selected tile, it would otherwise take its place.
      if (index <= before.selectedIndex) {
        workspace.setSelectedIndex(before.selectedIndex + 1);
      }
    }
    ref
        .read(browserPageStateProvider(tile).notifier)
        .openUnseen(url, private: private, size: size);
  }
}

/// The size of the window of Browser tile [windowId], if it has one.
@riverpod
Size? browserWindowSize(Ref ref, ApplicationTileId windowId) {
  final window = ref.watch(applicationTileStateProvider(windowId)).metaWindowId;
  return window == null
      ? null
      : ref.watch(metaWindowStateProvider(window)).geometry?.size;
}

/// Where Browser tile [windowId]'s tab is, for its address entry to attach
/// below it: the tab marks it, the entry follows it.
@riverpod
LayerLink browserTabLink(Ref ref, ApplicationTileId windowId) => LayerLink();

/// Whether Browser tile [windowId] shows its address entry.
@riverpod
class BrowserAddressEntry extends _$BrowserAddressEntry {
  @override
  bool build(ApplicationTileId windowId) {
    final subscription = ref.watch(browserEventsProvider).listen((event) {
      if (event case BrowserAddressRequestedMessage(
        :final tileId,
      ) when tileId == windowId.uuid) {
        state = true;
      }
    });
    ref.onDispose(subscription.cancel);
    return false;
  }

  void hide() => state = false;

  void toggle() => state = !state;
}

/// Whether the open page of Browser tile [windowId] waits for the user's word
/// before it changes session: private, or no longer.
@Riverpod(keepAlive: true)
class BrowserPrivacyQuestion extends _$BrowserPrivacyQuestion {
  @override
  bool build(ApplicationTileId windowId) {
    // The page went: there is nothing to ask any more.
    ref.listen(
      applicationTileStateProvider(windowId).select((window) => window.isOpen),
      (_, isOpen) {
        if (!isOpen) {
          ref.invalidateSelf();
        }
      },
    );
    return false;
  }

  void ask() => state = true;

  void cancel() => state = false;

  void accept() {
    state = false;
    // Shown over another tile, it is private as that one is.
    final tile =
        ref.read(hostedTilesProvider.notifier).hostOf(windowId) ?? windowId;
    final private = ref.read(applicationTileStateProvider(tile)).private;
    ref
        .read(applicationTileStateProvider(tile).notifier)
        .setPrivate(private: !private);
  }
}

/// How many pages are open in the tile Browser tile [windowId] is shown in,
/// over it or not: they change session together.
@riverpod
int browserPagesTogether(Ref ref, ApplicationTileId windowId) {
  final host =
      ref
          .watch(hostedTilesProvider)
          .where((hosted) => hosted.tile == windowId)
          .firstOrNull
          ?.host ??
      windowId;
  return [host, ...ref.watch(hostedTilesOfProvider(host))]
      .map((tile) => ref.watch(applicationTileStateProvider(tile)).native)
      .where(
        (native) => switch (native) {
          NativeSource(
            isOpen: true,
            state: BrowserNativeState(url: final url),
          ) =>
            url.isNotEmpty,
          _ => false,
        },
      )
      .length;
}

/// The large icon the tile of [page] shows, after [previous]: the page's own
/// once it came; until then (it comes after the load), the previous page's
/// while it stays on the same host, so the logo does not flicker on every
/// link followed.
String browserIconFor({
  required BrowserPage page,
  BrowserNativeState? previous,
}) => _keptOnSameHost(page, page.icon, previous?.url, previous?.icon);

/// The favicon the tile of [page] shows, after [previous]: the page's own, or,
/// while it has none yet (WebKit forgets it on each load until the new one
/// comes), the previous page's if it was on the same host.
String browserFaviconFor({
  required BrowserPage page,
  BrowserNativeState? previous,
}) => _keptOnSameHost(page, page.favicon, previous?.url, previous?.favicon);

/// [browserFaviconFor], for a private page's: [previous] is what the page
/// reported before, as its tile keeps nothing of it.
String browserFaviconDataFor({
  required BrowserPage page,
  BrowserPage? previous,
}) => page.favicon.isNotEmpty
    // Private no more.
    ? ''
    : _keptOnSameHost(
        page,
        page.faviconData,
        previous?.uri,
        previous?.faviconData,
      );

String _keptOnSameHost(
  BrowserPage page,
  String current,
  String? previousUrl,
  String? previousValue,
) {
  if (current.isNotEmpty || previousUrl == null) {
    return current;
  }
  final host = Uri.tryParse(page.uri)?.host;
  final previousHost = Uri.tryParse(previousUrl)?.host;
  return host != null && host.isNotEmpty && host == previousHost
      ? previousValue!
      : '';
}
