import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/dialog_area_entry.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/selected_dialog_for_window.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';

part 'browser_opened_pages.g.dart';

/// Gives the pages that pages open themselves (a `target=_blank` link,
/// `window.open`) a tile over their opener's (see `HostedTiles`), and closes
/// the tiles of those that close themselves, whether their tile is shown or
/// not.
@Riverpod(keepAlive: true)
class BrowserOpenedPages extends _$BrowserOpenedPages {
  @override
  void build() {
    final subscription = ref.watch(browserEventsProvider).listen((event) {
      switch (event) {
        case BrowserPageOpenedMessage():
          unawaited(_open(event));
        case BrowserPageClosedMessage(:final tileId):
          _close(ApplicationTileId(tileId));
        default:
      }
    });
    ref.onDispose(subscription.cancel);
  }

  Future<void> _open(BrowserPageOpenedMessage event) async {
    final opener = _openTile(ApplicationTileId(event.tileId));
    final opened = ApplicationTileId(event.openedTileId);
    final openerState = opener?.native?.state;
    if (opener == null || openerState is! BrowserNativeState) {
      // Its opener went meanwhile: nothing will show it.
      await BrowserPages.close(opened);
      return;
    }
    final hostedTiles = ref.read(hostedTilesProvider.notifier);
    final host = hostedTiles.hostOf(opener.windowId) ?? opener.windowId;
    final tile = hostedTiles.open(
      // In its opener's session: what that one was set to holds here too.
      BrowserNativeState(
        url: event.url,
        private: openerState.private,
        blockAds: openerState.blockAds,
        thirdPartyCookies: openerState.thirdPartyCookies,
      ),
      host: host,
      id: opened,
    );
    selectInDialogArea(ref, host, HostedTileEntry(tile));
    final page = ref.read(browserPageStateProvider(tile).notifier);
    // Read now: its opener may close as soon as it has opened it.
    final size = ref.read(browserWindowSizeProvider(opener.windowId));
    // The tile asks for the page's window as it is laid out, at its size: on
    // the second frame, as the area draws nothing on the first of its fade.
    // One that is not shown does not.
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (!ref.mounted || _openTile(tile) == null) {
      return;
    }
    page.openUnseen(event.url, private: openerState.private, size: size);
  }

  void _close(ApplicationTileId tile) {
    if (_openTile(tile) != null) {
      ref.applicationTileNotifier(tile).closeWindow();
    }
  }

  /// Tile [id], if there is one and it is open.
  ApplicationTile? _openTile(ApplicationTileId id) {
    if (!ref.read(windowManagerProvider).windows.contains(id)) {
      return null;
    }
    final tile = ref.readApplicationTile(id);
    return tile.isOpen ? tile : null;
  }
}
