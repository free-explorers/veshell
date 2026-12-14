import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/notification/model/notification_close_reason.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

part 'browser_notifications.g.dart';

/// Shows the pages' notifications as any application's, from their site: one
/// opened brings the page's tile back, and the page is told.
@Riverpod(keepAlive: true)
class BrowserNotifications extends _$BrowserNotifications {
  /// The shell's number of each notification of a page.
  final _shown = <int, int>{};

  @override
  void build() {
    final subscription = ref.watch(browserEventsProvider).listen((event) {
      switch (event) {
        case final BrowserNotifiedMessage message:
          _show(message);
        case BrowserNotificationClosedMessage(:final id):
          if (_shown.remove(id) case final shown?) {
            ref
                .read(notificationManagerProvider.notifier)
                .closeNotification(
                  shown,
                  reason: NotificationCloseReason.closedByCall,
                );
          }
        default:
          break;
      }
    });
    ref.onDispose(subscription.cancel);
  }

  void _show(BrowserNotifiedMessage message) {
    final tile = ApplicationTileId(message.tileId);
    final page = ref.read(applicationTileStateProvider(tile)).native?.state;
    if (page is! BrowserNativeState) {
      return;
    }
    final favicon = page.private ? '' : page.favicon;
    _shown[message.id] = ref
        .read(notificationManagerProvider.notifier)
        .addFromTile(
          tile,
          appId: favicon.isEmpty ? BrowserApplication.id : null,
          appName: browserDisplayUrl(message.origin),
          appIcon: favicon.isEmpty ? '' : Uri.file(favicon).toString(),
          summary: message.title,
          body: message.body,
          transient: page.private,
          onClosed: ({required opened}) {
            _shown.remove(message.id);
            unawaited(BrowserPages.notification(message.id, opened: opened));
          },
        );
  }
}
