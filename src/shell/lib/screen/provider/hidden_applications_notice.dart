import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/provider/active_monitor_ids.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/notification/model/system_notification_category.dart';
import 'package:shell/notification/provider/system_notification_manager.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/available_screen_list.dart';
import 'package:shell/screen/provider/monitor_for_screen.dart';
import 'package:shell/screen/provider/open_application_count.dart';
import 'package:shell/screen/provider/pointer_screen.dart';
import 'package:shell/screen/provider/screen_slot.dart';

part 'hidden_applications_notice.g.dart';

/// Popup channel name for the screen menu's button, in the slot whose main
/// screen is [mainScreenId].
String screenMenuNotificationChannel(ScreenId mainScreenId) =>
    'screen-menu:$mainScreenId';

/// The screens no monitor shows, each with how many applications run on it.
@riverpod
IMap<ScreenId, int> hiddenScreenApplicationCounts(Ref ref) => {
  for (final screenId in ref.watch(availableScreenListProvider))
    screenId: ref.watch(openApplicationCountForScreenProvider(screenId)),
}.lock;

/// Tells, next to the screen menu's button, that applications still run on the
/// screens of a monitor that was just unplugged. A screen the user hides (from
/// the screen menu or a hotkey) is not announced: they know.
///
/// The notice stays until it is dismissed or the menu is opened, and leaves by
/// itself once no application is hidden any more. Dismissed, it comes back
/// only when another monitor with applications is unplugged.
@Riverpod(keepAlive: true)
class HiddenApplicationsNotice extends _$HiddenApplicationsNotice {
  static const _key = 'hidden-applications';
  static const _showAction = 'show';

  /// Whether the notice has something to tell that was not dismissed. It can
  /// be waiting for a monitor, when the last one left was unplugged too.
  bool _isPending = false;

  /// The main screen of the slot the notice is shown in.
  ScreenId? _shownAt;

  @override
  void build() {
    ref
      ..listen(activeMonitorIdsProvider, (previous, next) {
        final unplugged = previous?.difference(next);
        if (unplugged == null || unplugged.isEmpty) return;
        // What derives from the monitors, as the hidden screens do, follows
        // once they have all been told.
        scheduleMicrotask(() {
          if (ref.mounted) _onUnplugged(unplugged);
        });
      })
      // Once shown, it follows the applications.
      ..listenHiddenScreenApplicationCounts((counts) {
        if (_isPending) _update(counts);
      });
  }

  void _onUnplugged(ISet<MonitorId> monitorIds) {
    final hiddenScreens = ref.hiddenScreenApplicationCounts;
    // An unplugged monitor keeps its layout for when it is back.
    _isPending |= monitorIds
        .expand(
          (monitorId) =>
              ref.read(monitorConfigurationStateProvider(monitorId)).screenList,
        )
        .expand((slot) => slot.shownScreenIds)
        .any((screenId) => (hiddenScreens[screenId] ?? 0) > 0);
    if (_isPending) _update(hiddenScreens);
  }

  /// Takes the notice away until another monitor with applications is
  /// unplugged.
  void dismiss() {
    _isPending = false;
    _withdraw();
  }

  void _update(IMap<ScreenId, int> hiddenScreens) {
    final count = hiddenScreens.values.fold(0, (sum, count) => sum + count);
    if (count == 0) {
      dismiss();
      return;
    }
    final target = _target();
    if (target != _shownAt) _withdraw();
    if (target == null) return;
    _shownAt = target;
    final l10n = ref.read(shellLocalizationsProvider);
    ref
        .read(systemNotificationManagerProvider.notifier)
        .showOnChannel(
          screenMenuNotificationChannel(target),
          key: _key,
          summary: l10n.openApplicationCount(count),
          body: l10n.stillOpenOnHiddenScreens,
          category: systemHiddenScreensCategory,
          actions: [(key: _showAction, label: l10n.showScreenHere)],
          onAction: (_) {
            _isPending = false;
            _shownAt = null;
            _showHiddenScreens(target);
          },
          onDismissed: () {
            _isPending = false;
            _shownAt = null;
          },
        );
  }

  /// The slot to show the notice in, by its main screen: where it already is,
  /// else the one under the pointer. The pointer's can be one just hidden: the
  /// first slot of the first monitor left takes over.
  ScreenId? _target() {
    for (final screenId in [_shownAt, ref.read(placementScreenProvider)]) {
      if (screenId != null &&
          ref.read(monitorForScreenProvider(screenId)) != null) {
        return ref.read(mainScreenIdProvider(screenId));
      }
    }
    for (final monitorId in ref.read(activeMonitorIdsProvider)) {
      final slots = ref
          .read(monitorConfigurationStateProvider(monitorId))
          .screenList;
      if (slots.isNotEmpty) return slots.first.screenId;
    }
    return null;
  }

  /// Merges the hidden screens with applications into [target]'s slot.
  void _showHiddenScreens(ScreenId target) {
    final monitorId = ref.read(monitorForScreenProvider(target));
    if (monitorId == null) return;
    final notifier = ref.read(
      monitorConfigurationStateProvider(monitorId).notifier,
    );
    for (final MapEntry(key: screenId, value: count)
        in ref.hiddenScreenApplicationCounts.entries) {
      if (count > 0) notifier.mergeScreen(screenId, targetScreenId: target);
    }
  }

  void _withdraw() {
    final shownAt = _shownAt;
    _shownAt = null;
    if (shownAt == null) return;
    ref
        .read(systemNotificationManagerProvider.notifier)
        .withdraw(screenMenuNotificationChannel(shownAt), key: _key);
  }
}

/// Access to [hiddenScreenApplicationCounts] for keepAlive providers.
///
/// riverpod_lint flags keepAlive providers that use auto-dispose ones. The
/// notice listens to this one for as long as it lives, so reading it is safe.
extension HiddenScreensAccess on Ref {
  IMap<ScreenId, int> get hiddenScreenApplicationCounts =>
      read(hiddenScreenApplicationCountsProvider);

  void listenHiddenScreenApplicationCounts(
    void Function(IMap<ScreenId, int> counts) onChange,
  ) => listen(
    hiddenScreenApplicationCountsProvider,
    (_, next) => onChange(next),
  );
}
