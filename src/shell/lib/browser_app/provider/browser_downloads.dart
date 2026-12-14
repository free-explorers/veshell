import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/default_applications/model/open_request.dart';
import 'package:shell/default_applications/provider/open_requests.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/provider/file_opener.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';

part 'browser_downloads.g.dart';

/// How many ended downloads a tile keeps.
const _keptDownloads = 20;

/// What the pages of each Browser tile downloaded since the shell started,
/// the newest first. One the user cancels leaves the list.
@Riverpod(keepAlive: true)
class BrowserDownloads extends _$BrowserDownloads {
  @override
  IMap<ApplicationTileId, IList<BrowserDownload>> build() {
    final subscription = ref.watch(browserEventsProvider).listen((event) {
      if (event case BrowserDownloadChangedMessage(
        :final tileId,
        :final download,
      )) {
        _apply(ApplicationTileId(tileId), download);
      }
    });
    ref.onDispose(subscription.cancel);
    return const IMapConst({});
  }

  void _apply(ApplicationTileId tile, BrowserDownload download) {
    // It goes on without its tile, which may be gone for good.
    final tileExists = ref.read(windowManagerProvider).windows.contains(tile);
    if (tileExists) {
      final known = state[tile] ?? const IListConst([]);
      final index = known.indexWhere((other) => other.id == download.id);
      _set(tile, switch (download.status) {
        BrowserDownloadStatus.cancelled => known.removeWhere(
          (other) => other.id == download.id,
        ),
        _ when index >= 0 => known.replace(index, download),
        _ => _trimmed(known.insert(0, download)),
      });
    }
    if (download.status
        case BrowserDownloadStatus.finished || BrowserDownloadStatus.failed) {
      _notify(tile, download, tileExists: tileExists);
    }
  }

  static IList<BrowserDownload> _trimmed(IList<BrowserDownload> downloads) {
    var ended = 0;
    return downloads
        .where((download) => download.isRunning || ++ended <= _keptDownloads)
        .toIList();
  }

  void _set(ApplicationTileId tile, IList<BrowserDownload> downloads) => state =
      downloads.isEmpty ? state.remove(tile) : state.add(tile, downloads);

  /// Tells that [download] ended: below its tab when its tile is in view
  /// ([BrowserEndedDownload]), else in a notification.
  void _notify(
    ApplicationTileId tile,
    BrowserDownload download, {
    required bool tileExists,
  }) {
    final l10n = ref.read(shellLocalizationsProvider);
    final page = tileExists
        ? ref.read(applicationTileStateProvider(tile)).native?.state
        : null;
    final notified = ref
        .read(notificationManagerProvider.notifier)
        .notifyForTile(
          tile,
          appId: BrowserApplication.id,
          appName: l10n.browser,
          summary: download.status == BrowserDownloadStatus.finished
              ? l10n.browserDownloadFinished
              : l10n.browserDownloadFailed,
          // A private page's leaves no name behind.
          body: page is BrowserNativeState && page.private
              ? ''
              : p.basename(download.path),
        );
    if (!notified && tileExists) {
      ref.read(browserEndedDownloadProvider(tile).notifier).show(download);
    }
  }

  void cancel(BrowserDownload download) =>
      unawaited(BrowserPages.cancelDownload(download.id));

  /// Empties [tile]'s list, but for what is under way.
  void clear(ApplicationTileId tile) => _set(
    tile,
    (state[tile] ?? const IListConst([]))
        .where((download) => download.isRunning)
        .toIList(),
  );

  /// Forgets [tile], which goes.
  void forget(ApplicationTileId tile) => state = state.remove(tile);

  /// Opens the file of [download] in its default application, whose window
  /// shows over [tile]. A saved page opens in Web, in a tile of its own: it is
  /// taken for a mail elsewhere.
  void open(ApplicationTileId tile, BrowserDownload download) {
    final from = ref.read(applicationTileStateProvider(tile)).metaWindowId;
    unawaited(
      p.extension(download.path) == '.mhtml'
          ? ref
                .read(openRequestsProvider.notifier)
                .open(
                  OpenRequest(
                    appId: BrowserApplication.id,
                    uris: [Uri.file(download.path)],
                    originMetaWindowId: from,
                  ),
                )
          : ref
                .read(fileOpenerProvider.notifier)
                .openFile(DirectoryPath(download.path), from: from),
    );
  }

  /// Shows the file of [download] in its folder, over [tile] when it is the
  /// shell's file manager that does.
  void showInFolder(ApplicationTileId tile, BrowserDownload download) =>
      unawaited(
        ref
            .read(openRequestsProvider.notifier)
            .open(
              OpenRequest(
                uris: [Uri.file(download.path)],
                select: true,
                originMetaWindowId: ref
                    .read(applicationTileStateProvider(tile))
                    .metaWindowId,
              ),
            ),
      );
}

/// The download of tile [windowId] that just ended while the tile is in view,
/// for as long as its tab tells it; null otherwise.
@riverpod
class BrowserEndedDownload extends _$BrowserEndedDownload {
  static const _shownFor = Duration(seconds: 6);

  Timer? _timer;

  @override
  BrowserDownload? build(ApplicationTileId windowId) {
    ref.onDispose(() => _timer?.cancel());
    return null;
  }

  void show(BrowserDownload download) {
    state = download;
    release();
  }

  /// Stays while the pointer is over it.
  void hold() => _timer?.cancel();

  void release() {
    _timer?.cancel();
    _timer = Timer(_shownFor, hide);
  }

  void hide() {
    _timer?.cancel();
    state = null;
  }
}

/// The share of [downloads] under way that is done, from 0 to 1: null in the
/// record while one's size is not known, and null when none is under way.
({double? value})? browserDownloadsProgress(
  Iterable<BrowserDownload> downloads,
) {
  var received = 0;
  var total = 0;
  var running = false;
  for (final download in downloads.where((download) => download.isRunning)) {
    running = true;
    if (download.total <= 0) {
      return (value: null);
    }
    received += download.received;
    total += download.total;
  }
  return running ? (value: (received / total).clamp(0, 1).toDouble()) : null;
}
