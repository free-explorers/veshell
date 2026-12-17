import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/model/dbus_notification.serializable.dart';
import 'package:shell/notification/model/notification.serializable.dart';
import 'package:shell/notification/model/notification_hints.serializable.dart';
import 'package:shell/notification/model/system_notification_category.dart';
import 'package:shell/notification/provider/notification_channel.dart';
import 'package:shell/platform/model/event/brightness_changed/brightness_changed.serializable.dart';
import 'package:shell/platform/model/event/platform_event.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/screen/provider/pointer_screen.dart';
import 'package:shell/window/model/window_id.serializable.dart';

part 'system_notification_manager.g.dart';

/// The kind of a transient system notification. The kind is the identity used
/// to replace an earlier popup of the same kind instead of stacking (a held
/// volume key must not pile up one popup per step).
enum SystemNotificationKind { volume, brightness, batteryLow, batteryCritical }

/// How long a volume/brightness OSD stays on screen.
const systemOsdDuration = Duration(seconds: 2);

/// How long a low-battery warning stays on screen. A critical warning does not
/// expire on its own: it stays until dismissed (the D-Bus `0` timeout).
const systemBatteryLowDuration = Duration(seconds: 8);

/// A button of a notice about a tile ([SystemNotificationManager.showForTile]).
typedef SystemNotificationAction = ({String key, String label});

/// What a notice about a tile tells of its answer.
typedef _TileNotice = ({
  String channel,
  void Function(String action)? onAction,
  void Function()? onDismissed,
});

/// Shows the shell's own transient notifications — volume, brightness and
/// battery — the same way a D-Bus notification is shown: as an anchored popup
/// that disappears on its own. They are synthesized (`isSynthetic`), so they
/// never enter the persisted notification history and emit no D-Bus signals.
///
/// Each [SystemNotificationKind] has a stable id, so re-showing the same kind
/// replaces the live popup in place. The popup is always pushed to the focused
/// screen's channel; if focus moved since the last popup, the previous one is
/// torn down first.
///
/// It also shows what the shell says about a tile, below its tab
/// ([showForTile]): a login's one-time code copied, the site to add to the
/// entry that filled it.
@Riverpod(keepAlive: true)
class SystemNotificationManager extends _$SystemNotificationManager {
  /// Channel currently hosting each kind's popup, so the previous popup can be
  /// torn down when the focused screen changes.
  final _popupChannelByKind = <SystemNotificationKind, String>{};

  /// Stable (negative) id per kind. Negative ids never collide with the
  /// positive ids `NotificationManager` assigns to real notifications.
  final _idByKind = <SystemNotificationKind, int>{};
  int _nextId = -1;

  /// Stable id per notice about a tile, by its tile and key.
  final _idByTileNotice = <(ApplicationTileId, String), int>{};

  /// The notices about a tile on screen, by id.
  final _tileNotices = <int, _TileNotice>{};

  @override
  void build() {
    final subscription = ref.watch(platformManagerProvider).listen(_onEvent);
    ref.onDispose(subscription.cancel);
  }

  void _onEvent(PlatformEvent event) {
    switch (event) {
      // The Helm slider shows the level itself, and the startup sync is not
      // a change: only the brightness keys pop the OSD up.
      case BrightnessChangedEvent(:final message)
          when message.source == BrightnessChangeSource.keys:
        showBrightness(message.fraction);
      default:
        break;
    }
  }

  /// Shows the current output volume. [muted] renders a muted icon and an empty
  /// bar; otherwise the bar follows [volume].
  void showVolume({required double volume, required bool muted}) {
    final percent = (volume.clamp(0.0, 1.0) * 100).round();
    _show(
      SystemNotificationKind.volume,
      summary: ref.read(shellLocalizationsProvider).volume,
      body: muted
          ? ref.read(shellLocalizationsProvider).muted
          : ref.read(shellLocalizationsProvider).percentValue(percent),
      category: muted ? systemVolumeMutedCategory : systemVolumeCategory,
      value: muted ? 0 : percent,
      timeout: systemOsdDuration,
    );
  }

  /// Shows the current display brightness as a fraction in `0.0..1.0`.
  void showBrightness(double fraction) {
    final percent = (fraction.clamp(0.0, 1.0) * 100).round();
    _show(
      SystemNotificationKind.brightness,
      summary: ref.read(shellLocalizationsProvider).brightness,
      body: ref.read(shellLocalizationsProvider).percentValue(percent),
      category: systemBrightnessCategory,
      value: percent,
      timeout: systemOsdDuration,
    );
  }

  /// Shows a battery warning. A critical warning does not auto-expire.
  void showBattery({required double percentage, required bool isCritical}) {
    final percent = percentage.clamp(0.0, 100.0).round();
    _show(
      isCritical
          ? SystemNotificationKind.batteryCritical
          : SystemNotificationKind.batteryLow,
      summary: isCritical
          ? ref.read(shellLocalizationsProvider).batteryCritical
          : ref.read(shellLocalizationsProvider).batteryLow,
      body: ref.read(shellLocalizationsProvider).batteryRemaining(percent),
      category: systemBatteryCategory,
      value: percent,
      timeout: isCritical ? null : systemBatteryLowDuration,
    );
  }

  /// Shows a notice about tile [tile] below its tab, replacing the one of the
  /// same [key] there. [actions] are its buttons: [onAction] is told the one
  /// pressed, [onDismissed] that it went unanswered (closed, or expired after
  /// [timeout]; never without one). Answered, it goes away.
  void showForTile(
    ApplicationTileId tile, {
    required String key,
    required String summary,
    required String category,
    String body = '',
    Duration? timeout,
    List<SystemNotificationAction> actions = const [],
    void Function(String action)? onAction,
    void Function()? onDismissed,
  }) {
    final channel = windowNotificationChannel(tile);
    final id = _idByTileNotice.putIfAbsent((tile, key), () => _nextId--);
    _tileNotices[id] = (
      channel: channel,
      onAction: onAction,
      onDismissed: onDismissed,
    );
    final notification = Notification(
      id: id,
      appId: null,
      dbusNotification: DbusNotification(
        pid: null,
        appName: ref.read(shellLocalizationsProvider).system,
        replacesId: 0,
        appIcon: '',
        summary: summary,
        body: body,
        actions: [
          for (final action in actions) ...[action.key, action.label],
        ],
        hints: NotificationHints(category: category),
        expireTimeout: timeout?.inMilliseconds ?? 0,
      ),
      createdAt: DateTime.now(),
      targetWindowId: tile,
      isSynthetic: true,
    );
    ref
        .notificationChannelNotifier(channel)
        .add(
          notification,
          timeout: timeout,
          onExpire: () => _tileNotices.remove(id)?.onDismissed?.call(),
        );
  }

  /// The button [action] of the notice [id] was pressed.
  void act(int id, String action) {
    final notice = _tileNotices.remove(id);
    if (notice == null) {
      return;
    }
    ref.notificationChannelNotifier(notice.channel).remove(id);
    notice.onAction?.call(action);
  }

  /// The notice [id], on the popups of [channel], was closed.
  void dismiss(int id, String channel) {
    ref.notificationChannelNotifier(channel).remove(id);
    _tileNotices.remove(id)?.onDismissed?.call();
  }

  void _show(
    SystemNotificationKind kind, {
    required String summary,
    required String body,
    required String category,
    required Duration? timeout,
    int? value,
  }) {
    final screenId = ref.read(placementScreenProvider);
    if (screenId == null) {
      return;
    }
    final id = _idByKind.putIfAbsent(kind, () => _nextId--);
    final previousChannel = _popupChannelByKind[kind];
    if (previousChannel != null && previousChannel != screenId) {
      ref.notificationChannelNotifier(previousChannel).remove(id);
    }
    _popupChannelByKind[kind] = screenId;

    final notification = Notification(
      id: id,
      appId: null,
      dbusNotification: DbusNotification(
        pid: null,
        appName: ref.read(shellLocalizationsProvider).system,
        replacesId: 0,
        appIcon: '',
        summary: summary,
        body: body,
        actions: const [],
        hints: NotificationHints(category: category, value: value),
        expireTimeout: timeout?.inMilliseconds ?? 0,
      ),
      createdAt: DateTime.now(),
      isSynthetic: true,
    );
    ref
        .notificationChannelNotifier(screenId)
        .add(
          notification,
          timeout: timeout,
          onExpire: () {
            if (_popupChannelByKind[kind] == screenId) {
              _popupChannelByKind.remove(kind);
            }
          },
        );
  }
}
