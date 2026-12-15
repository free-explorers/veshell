import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/model/monitor_manager_state.serializable.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/monitor/provider/effective_mirror_source.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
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
/// reconnects, screens it used that were reassigned to another connected
/// monitor while it was away are dropped from its configuration so the current
/// owner keeps them, and so are screens deleted while it was away.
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
      for (final monitorId in connectedIds.difference(previousIds)) {
        _reconcileConnectedMonitor(monitorId, connectedIds);
      }
    });

    final connectedMonitorIds = ref
        .watch(connectedMonitorListProvider)
        .map((monitor) => monitor.name)
        .toISet();
    state = state.copyWith(
      knownMonitorIds: state.knownMonitorIds.addAll(connectedMonitorIds),
    );

    return state;
  }

  /// Reconciles the shell layout of [monitorId] after it just connected.
  ///
  /// Screens another connected monitor claimed while [monitorId] was away are
  /// dropped from its configuration (the current owner keeps them), as are
  /// screens deleted meanwhile, and a monitor left with no screens is given a
  /// fresh one. The fresh screen is
  /// created here rather than in the widget so the widget's auto-create can be
  /// limited to monitors the shell has never configured; a user who empties a
  /// monitor therefore keeps it empty while it stays connected.
  void _reconcileConnectedMonitor(
    MonitorId monitorId,
    ISet<MonitorId> connectedIds,
  ) {
    // A mirroring monitor presents the source monitor's content and must not
    // be given screens of its own. Its retained configuration is restored when
    // the mirror is turned off.
    if (ref.read(effectiveMirrorSourceProvider(monitorId)) != null) {
      return;
    }
    _dropUnavailableScreens(monitorId, connectedIds);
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

  /// Removes from [monitorId]'s configuration every screen another connected
  /// monitor already owns, so a reconnect never produces two owners for the
  /// same screen, and every screen that no longer exists.
  ///
  /// A screen deleted from the screen menu while its monitor was unplugged is
  /// only dropped from the connected monitors' layouts. Kept here, it would
  /// leave the monitor showing a deleted screen: blank, absent from the screen
  /// list, and stopping the monitor from getting a fresh one.
  void _dropUnavailableScreens(
    MonitorId monitorId,
    ISet<MonitorId> connectedIds,
  ) {
    final configuration = ref.read(
      monitorConfigurationStateProvider(monitorId),
    );
    final existingScreenIds = ref.read(screenManagerProvider).screenIds;
    for (final screenConfiguration in configuration.screenList) {
      final screenId = screenConfiguration.screenId;
      final deleted = !existingScreenIds.contains(screenId);
      final ownedElsewhere = connectedIds.any(
        (otherMonitorId) =>
            otherMonitorId != monitorId &&
            ref
                .read(monitorConfigurationStateProvider(otherMonitorId))
                .screenList
                .any((other) => other.screenId == screenId),
      );
      if (deleted || ownedElsewhere) {
        ref
            .read(monitorConfigurationStateProvider(monitorId).notifier)
            .removeScreenConfiguration(screenId);
      }
    }
  }
}
