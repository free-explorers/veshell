import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/model/monitor_manager_state.serializable.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/monitor/provider/effective_mirror_source.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';

part 'monitor_manager.g.dart';

/// Registry of every monitor the shell has seen.
///
/// The registry is append-only: ids are never removed on disconnect, so the
/// [MonitorConfigurationState] persisted under a connector name can be restored
/// when the monitor is plugged back in. Whether a known monitor currently owns
/// its screens is decided by `activeMonitorIds`, not by this set.
///
/// This notifier is also the single reconcile point for hotplug: when a monitor
/// reconnects, the screens it used return to it from the monitors that showed
/// them while it was away, and the ones deleted meanwhile are dropped.
///
/// See `docs/specifications/monitor.md` (sections "State ownership" and
/// "Disconnect and reconnect") for the full model.
@Riverpod(keepAlive: true)
@JsonPersist()
class MonitorManager extends _$MonitorManager {
  String get persistKey => 'monitor_manager';

  @override
  MonitorManagerState build() {
    persist(
      key: persistKey,
      ref.watch(persistentStorageStateProvider).requireValue,
      options: const StorageOptions(cacheTime: StorageCacheTime.unsafe_forever),
    );

    state =
        stateOrNull ?? MonitorManagerState(knownMonitorIds: <MonitorId>{}.lock);

    ref.listen(connectedMonitorListProvider, (previous, next) {
      final previousIds =
          previous?.map((monitor) => monitor.name).toISet() ??
          <MonitorId>{}.lock;
      final connectedIds = next.map((monitor) => monitor.name).toISet();
      final cameBack = connectedIds.difference(state.connectedMonitorIds);
      for (final monitorId in connectedIds.difference(previousIds)) {
        _reconcileConnectedMonitor(
          monitorId,
          connectedIds,
          takesScreensBack: cameBack.contains(monitorId),
        );
      }
      // No monitor at all is the compositor going away, or every output being
      // off: nothing could be lent meanwhile.
      if (connectedIds.isNotEmpty) {
        state = state.copyWith(
          knownMonitorIds: state.knownMonitorIds.addAll(connectedIds),
          connectedMonitorIds: connectedIds,
        );
      }
    });

    // Read, not watched: a rebuild would restore the state from the storage,
    // which the listener's last change may not have reached yet.
    final connectedMonitorIds = ref
        .read(connectedMonitorListProvider)
        .map((monitor) => monitor.name)
        .toISet();
    return state.copyWith(
      knownMonitorIds: state.knownMonitorIds.addAll(connectedMonitorIds),
    );
  }

  /// Reconciles the shell layout of [monitorId] after it just connected.
  ///
  /// The screens it lent to other monitors while it was away return to it
  /// ([takesScreensBack]), the ones deleted meanwhile are dropped from its
  /// configuration, and a monitor left with no screens is given a fresh one.
  /// The fresh screen is
  /// created here rather than in the widget so the widget's auto-create can be
  /// limited to monitors the shell has never configured; a user who empties a
  /// monitor therefore keeps it empty while it stays connected.
  void _reconcileConnectedMonitor(
    MonitorId monitorId,
    ISet<MonitorId> connectedIds, {
    required bool takesScreensBack,
  }) {
    // A mirroring monitor presents the source monitor's content and must not
    // be given screens of its own. Its retained configuration is restored when
    // the mirror is turned off.
    if (ref.read(effectiveMirrorSourceProvider(monitorId)) != null) {
      return;
    }
    _settleSharedScreens(
      monitorId,
      connectedIds,
      takesScreensBack: takesScreensBack,
    );
    final configuration = ref.read(
      monitorConfigurationStateProvider(monitorId),
    );
    if (configuration.screenList.isNotEmpty) {
      return;
    }
    final newScreenId = ref
        .read(screenManagerProvider.notifier)
        .createNewScreen();
    ref
        .read(monitorConfigurationStateProvider(monitorId).notifier)
        .addNewScreenConfiguration(newScreenId);
  }

  /// Leaves a single owner to each screen both [monitorId] and another
  /// connected monitor list: [monitorId] when it [takesScreensBack], the other
  /// one otherwise. Every screen that no longer exists is dropped.
  ///
  /// A screen deleted from the screen menu while its monitor was unplugged is
  /// only dropped from the connected monitors' layouts. Kept here, it would
  /// leave the monitor showing a deleted screen: blank, absent from the screen
  /// list, and stopping the monitor from getting a fresh one.
  void _settleSharedScreens(
    MonitorId monitorId,
    ISet<MonitorId> connectedIds, {
    required bool takesScreensBack,
  }) {
    MonitorConfigurationState notifierOf(MonitorId id) =>
        ref.read(monitorConfigurationStateProvider(id).notifier);
    bool lists(MonitorId id, ScreenId screenId) => ref
        .read(monitorConfigurationStateProvider(id))
        .screenList
        .any((slot) => slot.shows(screenId));

    final existingScreenIds = ref.read(screenManagerProvider).screenIds;
    final screenIds = [
      for (final slot
          in ref.read(monitorConfigurationStateProvider(monitorId)).screenList)
        ...slot.shownScreenIds,
    ];
    final others = connectedIds.remove(monitorId);
    final borrowers = <MonitorId>{};
    for (final screenId in screenIds) {
      if (!existingScreenIds.contains(screenId)) {
        notifierOf(monitorId).removeScreenConfiguration(screenId);
        continue;
      }
      for (final borrower in others.where((id) => lists(id, screenId))) {
        if (!takesScreensBack) {
          notifierOf(monitorId).removeScreenConfiguration(screenId);
          break;
        }
        notifierOf(borrower).removeScreenConfiguration(screenId);
        borrowers.add(borrower);
      }
    }
    // A monitor that only showed borrowed screens goes on with one of its own.
    for (final borrower in borrowers) {
      if (ref
          .read(monitorConfigurationStateProvider(borrower))
          .screenList
          .isEmpty) {
        notifierOf(borrower).addScreen();
      }
    }
  }
}
