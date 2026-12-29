import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_downloads.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/notification/model/notification.serializable.dart';
import 'package:shell/notification/model/notification_manager_state.serializable.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_manager_state.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';

const _tile = ApplicationTileId('tile');

class _Windows extends WindowManager {
  @override
  WindowManagerState build() =>
      WindowManagerState(windows: <WindowId>{_tile}.lock);
}

class _Tile extends ApplicationTileState {
  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: 'veshell.browser'),
    source: const TileSource.native(state: BrowserNativeState(), isOpen: true),
  );
}

class _Notifications extends NotificationManager {
  static final shown = <(String, String)>[];
  static bool isInView = false;

  @override
  NotificationManagerState build() => NotificationManagerState(
    notificationMap: <int, Notification>{}.lock,
    lastIndex: 0,
  );

  @override
  bool notifyForTile(
    ApplicationTileId windowId, {
    required String appId,
    required String appName,
    required String summary,
    String body = '',
  }) {
    if (isInView) {
      return false;
    }
    shown.add((windowId.uuid, body));
    return true;
  }
}

BrowserDownload _download(
  String id, {
  int received = 0,
  int total = 100,
  BrowserDownloadStatus status = BrowserDownloadStatus.running,
  bool private = false,
}) => BrowserDownload(
  id: id,
  path: '/downloads/$id.pdf',
  received: received,
  total: total,
  status: status,
  private: private,
);

void main() {
  late StreamController<BrowserEvent> events;
  late ProviderContainer container;

  setUp(() {
    _Notifications.shown.clear();
    _Notifications.isInView = false;
    events = StreamController.broadcast(sync: true);
    container = ProviderContainer(
      overrides: [
        browserEventsProvider.overrideWithValue(events.stream),
        windowManagerProvider.overrideWith(_Windows.new),
        applicationTileStateProvider(_tile).overrideWith(_Tile.new),
        notificationManagerProvider.overrideWith(_Notifications.new),
      ],
    )..listen(browserDownloadsProvider, (_, _) {});
    addTearDown(container.dispose);
    addTearDown(events.close);
  });

  void report(BrowserDownload download, {String tile = 'tile'}) => events.add(
    BrowserDownloadChangedMessage(tileId: tile, download: download),
  );
  List<String> listed() => [
    for (final download
        in container.read(browserDownloadsProvider)[_tile] ??
            const IListConst<BrowserDownload>([]))
      '${download.id} ${download.status.name} ${download.received}',
  ];

  test('a tile lists its downloads, the newest first, as they go', () {
    report(_download('a'));
    report(_download('b'));
    report(_download('a', received: 50));
    expect(listed(), ['b running 0', 'a running 50']);
    expect(_Notifications.shown, isEmpty);

    report(
      _download('a', received: 100, status: BrowserDownloadStatus.finished),
    );
    expect(listed(), ['b running 0', 'a finished 100']);
    expect(_Notifications.shown, [('tile', 'a.pdf')]);
  });

  test('clearing keeps what is under way, cancelling removes it', () {
    report(_download('a', status: BrowserDownloadStatus.failed));
    report(_download('b'));
    container.read(browserDownloadsProvider.notifier).clear(_tile);
    expect(listed(), ['b running 0']);

    report(_download('b', status: BrowserDownloadStatus.cancelled));
    expect(container.read(browserDownloadsProvider), isEmpty);
  });

  test('a list does not grow for ever', () {
    for (var i = 0; i < 30; i++) {
      report(_download('$i'));
      report(_download('$i', status: BrowserDownloadStatus.finished));
    }
    expect(listed(), hasLength(lessThanOrEqualTo(21)));
    expect(listed().first, startsWith('29'));
  });

  test('a download whose tile is gone only says that it ended', () {
    report(_download('a'), tile: 'gone');
    report(
      _download('a', status: BrowserDownloadStatus.finished),
      tile: 'gone',
    );
    expect(container.read(browserDownloadsProvider), isEmpty);
    expect(_Notifications.shown, [('gone', 'a.pdf')]);
  });

  test("a private page's leaves no name, even once its tile is gone", () {
    for (final tile in ['tile', 'gone']) {
      report(
        _download('a', status: BrowserDownloadStatus.finished, private: true),
        tile: tile,
      );
    }
    expect(_Notifications.shown, [('tile', ''), ('gone', '')]);
  });

  test('one that ends in view is told by its tab, for a while', () {
    fakeAsync((async) {
      _Notifications.isInView = true;
      final ended = browserEndedDownloadProvider(_tile);
      container.listen(ended, (_, _) {});
      report(_download('a'));
      expect(container.read(ended), isNull);
      report(_download('a', status: BrowserDownloadStatus.finished));
      expect(container.read(ended)?.id, 'a');
      expect(_Notifications.shown, isEmpty);

      // It stays under the pointer.
      container.read(ended.notifier).hold();
      async.elapse(const Duration(minutes: 1));
      expect(container.read(ended), isNotNull);
      container.read(ended.notifier).release();
      async.elapse(const Duration(minutes: 1));
      expect(container.read(ended), isNull);
    });
  });

  test('the progress is that of all those under way', () {
    expect(browserDownloadsProgress([]), isNull);
    expect(
      browserDownloadsProgress([
        _download('a', status: BrowserDownloadStatus.finished),
      ]),
      isNull,
    );
    expect(
      browserDownloadsProgress([
        _download('a', received: 100),
        _download('b', total: 300),
      ])?.value,
      0.25,
    );
    final unknown = browserDownloadsProgress([
      _download('a', received: 5, total: 0),
    ]);
    expect(unknown, isNotNull);
    expect(unknown?.value, isNull);
  });
}
