import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/notification/model/notification.serializable.dart'
    as model;
import 'package:shell/notification/model/system_notification_category.dart';
import 'package:shell/notification/provider/notification_channel.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/notification/provider/system_notification_manager.dart';
import 'package:shell/notification/widget/notification.dart';
import 'package:shell/theme/provider/theme.dart';

/// Where the popup is anchored relative to its child.
enum NotificationAnchor {
  /// To the right of the child (e.g. a workspace button).
  right,

  /// To the right of the child, growing upwards (a button at the bottom of the
  /// screen).
  rightUpwards,

  /// Below the child (e.g. a tileable panel button).
  below,
}

/// Shows the notifications of [channel] as an overlay anchored to [child].
class NotificationArea extends HookConsumerWidget {
  /// Const constructor.
  const NotificationArea({
    required this.channel,
    required this.child,
    this.anchor = NotificationAnchor.right,
    this.offset = Offset.zero,
    this.maxWidth = 360,
    super.key,
  });

  /// The channel whose notifications are displayed.
  final String channel;

  /// The widget the popup is anchored to.
  final Widget child;

  /// The side of [child] the popup is anchored to.
  final NotificationAnchor anchor;

  /// Extra offset applied to the popup.
  final Offset offset;

  /// Maximum popup width.
  final double maxWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notificationList = ref.watch(notificationChannelProvider(channel));
    final controller = useMemoized(OverlayPortalController.new);
    final link = useMemoized(LayerLink.new);
    useEffect(() {
      if (notificationList.isEmpty && controller.isShowing) {
        WidgetsBinding.instance.addPostFrameCallback((d) => controller.hide());
      }
      if (notificationList.isNotEmpty && !controller.isShowing) {
        WidgetsBinding.instance.addPostFrameCallback((d) => controller.show());
      }
      return null;
    }, [notificationList]);

    // The popup's top-left corner is placed next to the target.
    final (targetAnchor, followerAnchor) = switch (anchor) {
      NotificationAnchor.right => (Alignment.topRight, Alignment.topLeft),
      NotificationAnchor.rightUpwards => (
        Alignment.bottomRight,
        Alignment.bottomLeft,
      ),
      NotificationAnchor.below => (Alignment.bottomLeft, Alignment.topLeft),
    };

    // Only the popup corner nearest the target stays square, so the popup reads
    // as an arrow pointing at it.
    final borderRadius = _popupBorderRadius(followerAnchor);

    return CompositedTransformTarget(
      link: link,
      child: OverlayPortal(
        controller: controller,
        overlayChildBuilder: (context) {
          return Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: link,
              targetAnchor: targetAnchor,
              followerAnchor: followerAnchor,
              offset: offset,
              child: Material(
                color: Colors.transparent,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 16,
                    children: [
                      for (final notification in notificationList)
                        _buildPopup(context, ref, notification, borderRadius),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
        child: child,
      ),
    );
  }

  /// Builds one popup card.
  ///
  /// A system notification (volume, brightness, battery) is a transient popup
  /// owned by its channel: dismissing it simply removes it. Every other
  /// notification — a D-Bus one or a synthesized attention entry — is closed
  /// and opened through [NotificationManager], so its persisted state, signals
  /// and attention bookkeeping stay consistent.
  Widget _buildPopup(
    BuildContext context,
    WidgetRef ref,
    model.Notification notification,
    BorderRadius borderRadius,
  ) {
    final isSystem =
        notification.isSynthetic &&
        systemNotificationCategories.contains(
          notification.dbusNotification.hints.category,
        );
    void removePopup() => ref
        .read(systemNotificationManagerProvider.notifier)
        .dismiss(notification.id, channel);

    return Card(
      // Keyed: an expanded entry keeps its state as others come and go.
      key: ValueKey(notification.id),
      // The `Column` spacing is the whole gap between two notifications; keep
      // only the horizontal margin so the card's default 4px vertical margin
      // cannot add to it.
      margin: const EdgeInsets.symmetric(horizontal: 4),
      // The body's ink is rectangular: clip it to the card's rounded shape.
      clipBehavior: Clip.antiAlias,
      color: Theme.of(context).colorScheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: borderRadius,
        side: BorderSide(
          color: Theme.of(context).colorScheme.primary,
          width: 2,
        ),
      ),
      child: NotificationWidget(
        notification: notification,
        onAction: isSystem
            ? (actionKey) => ref
                  .read(systemNotificationManagerProvider.notifier)
                  .act(notification.id, actionKey)
            : (actionKey) {
                ref
                    .read(notificationManagerProvider.notifier)
                    .invokeAction(notification.id, actionKey);
              },
        onOpen: () {
          if (isSystem) {
            // A system notification has nowhere to go: tapping dismisses it.
            removePopup();
          } else {
            ref
                .read(notificationManagerProvider.notifier)
                .openNotification(notification.id);
          }
        },
        onClose: () {
          if (isSystem) {
            removePopup();
          } else {
            ref
                .read(notificationManagerProvider.notifier)
                .dismissNotification(notification.id);
          }
        },
      ),
    );
  }
}

/// Rounds every corner except the one at [attach], which stays square.
BorderRadius _popupBorderRadius(Alignment attach) {
  const round = Radius.circular(surfaceRadius);
  return BorderRadius.only(
    topLeft: attach == Alignment.topLeft ? Radius.zero : round,
    topRight: attach == Alignment.topRight ? Radius.zero : round,
    bottomLeft: attach == Alignment.bottomLeft ? Radius.zero : round,
    bottomRight: attach == Alignment.bottomRight ? Radius.zero : round,
  );
}
