import 'package:collection/collection.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/model/monitor_configuration.serializable.dart';
import 'package:shell/monitor/model/screen_configuration.serializable.dart';
import 'package:shell/monitor/provider/active_monitor_ids.dart';
import 'package:shell/monitor/provider/monitor_configuration_flex.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';

part 'monitor_configuration_state.g.dart';

/// Authoritative **shell layout** for one monitor: the screens it shows and the
/// split direction between them.
///
/// This state is Flutter-only and keyed by the monitor's connector name; it is
/// never written to `monitor/<connector>.json` and Rust does not consume it.
/// See `docs/specifications/monitor.md`, section "State ownership", for the
/// full ownership model.
@Riverpod(keepAlive: true)
@JsonPersist()
class MonitorConfigurationState extends _$MonitorConfigurationState {
  /// Whether this monitor has an authored configuration, as opposed to the
  /// empty default built for a monitor the shell has never seen.
  ///
  /// It is session state, not persisted: it lets `MonitorWidget` tell "never
  /// configured, give it a screen" from "the user emptied it, leave it empty".
  /// It only stops the widget from refilling a monitor, so an emptied monitor
  /// stays empty while it is connected; reconnecting or restarting the shell
  /// goes through `MonitorManager`, which gives a monitor with no screens a
  /// fresh one.
  bool get isInitialized => _initialized ?? false;
  bool? _initialized;

  @override
  MonitorConfiguration build(MonitorId monitorId) {
    persist(
      ref.watch(persistentStorageStateProvider).requireValue,
      options: const StorageOptions(cacheTime: StorageCacheTime.unsafe_forever),
    );
    _initialized ??= stateOrNull != null;
    return stateOrNull ??
        MonitorConfiguration(
          screenList: IList(),
          displayMode: ScreenDisplayMode.splitHorizontal,
        );
  }

  void addNewScreenConfiguration(ScreenId screenId) {
    _initialized = true;
    state = state.copyWith(
      screenList: _withSavedFlex(
        addScreenToLayout(
          state.screenList,
          screenId,
          primaryForMonitor: monitorId,
        ),
      ),
    );
  }

  /// Adds a slot to this monitor, going back to the layout the user last had
  /// with that many ([_savedLayout]).
  ///
  /// The first time, the new slot is for the last merged screen, when there is
  /// one, else the first screen no monitor shows, or a new one when every
  /// screen is shown.
  void addScreen() {
    _saveLayoutIfNew();
    final saved = _savedLayout(state.screenList.length + 1);
    if (saved != null) {
      _initialized = true;
      state = state.copyWith(screenList: saved);
      return;
    }
    final merged = state.screenList
        .lastWhereOrNull((slot) => slot.mergedScreenIds.isNotEmpty)
        ?.mergedScreenIds
        .last;
    if (merged != null) {
      _release(merged);
    }
    addNewScreenConfiguration(merged ?? _freeOrNewScreen());
    _saveLayout();
  }

  /// Gives this monitor a screen when another one took its last: the first no
  /// monitor shows, or a new one. The user did not choose it, so the saved
  /// layouts are neither used nor changed.
  void fillIfEmpty() {
    if (state.screenList.isEmpty) {
      addNewScreenConfiguration(_freeOrNewScreen());
    }
  }

  ScreenId _freeOrNewScreen() =>
      _freeScreenIds().firstOrNull ??
      ref.read(screenManagerProvider.notifier).createNewScreen();

  /// Removes a slot, going back to the layout the user last had with that many
  /// ([_savedLayout]). The first time, the last slot goes, hiding its screens.
  void removeLastScreenConfiguration() {
    if (state.screenList.isEmpty) {
      return;
    }
    _saveLayoutIfNew();
    final saved = _savedLayout(state.screenList.length - 1);
    if (saved != null) {
      state = state.copyWith(screenList: saved);
      return;
    }
    state = state.copyWith(
      screenList: _withSavedFlex(removeLastScreenFromLayout(state.screenList)),
    );
    _saveLayout();
  }

  /// Saves the slots for their count, after the user changed them. What changes
  /// them otherwise (a screen going back to its monitor) leaves the user's
  /// choice as it was.
  void _saveLayout() {
    if (state.screenList.isEmpty) return;
    state = state.copyWith(
      layoutForScreenCount: state.layoutForScreenCount.add(
        '${state.screenList.length}',
        state.screenList,
      ),
    );
  }

  /// Saves slots the user never changed, before they are left.
  void _saveLayoutIfNew() {
    if (!state.layoutForScreenCount.containsKey('${state.screenList.length}')) {
      _saveLayout();
    }
  }

  /// The slots saved for [count] of them, or `null` when there are none.
  ///
  /// A screen deleted since, or shown by another monitor, is left out. A slot
  /// left with none takes one shown until now, else one no monitor shows, or a
  /// new one.
  IList<ScreenConfiguration>? _savedLayout(int count) {
    final saved = state.layoutForScreenCount['$count'];
    if (saved == null) return null;
    final existing = ref.read(screenManagerProvider).screenIds;
    final slots = [
      for (final slot in saved)
        slot.shownScreenIds
            .where(
              (screenId) =>
                  !existing.contains(screenId) ||
                  _otherMonitorShowing(screenId) != null,
            )
            .fold<ScreenConfiguration?>(
              slot,
              (slot, screenId) => slot?.without(screenId),
            ),
    ];
    final kept = {for (final slot in slots) ...?slot?.shownScreenIds};
    final substitutes = {
      for (final slot in state.screenList) ...slot.shownScreenIds,
      ..._freeScreenIds(),
    }.where((id) => existing.contains(id) && !kept.contains(id)).iterator;
    final inView = {for (final slot in state.screenList) slot.activeId};
    return [
      for (final (index, slot) in slots.indexed)
        if (slot != null)
          // A screen in view stays in view in its slot.
          slot.copyWith(
            activeScreenId:
                slot.shownScreenIds.firstWhereOrNull(inView.contains) ??
                slot.activeScreenId,
          )
        else
          ScreenConfiguration(
            flex: saved[index].flex,
            primaryForMonitor: saved[index].primaryForMonitor,
            screenId: substitutes.moveNext()
                ? substitutes.current
                : ref.read(screenManagerProvider.notifier).createNewScreen(),
          ),
    ].lock;
  }

  /// The screens no monitor shows.
  ///
  /// Not `availableScreenListProvider`: it watches this very provider, so
  /// reading it from here is a dependency cycle.
  Iterable<ScreenId> _freeScreenIds() => ref
      .read(screenManagerProvider)
      .screenIds
      .where(
        (screenId) =>
            !state.screenList.any((slot) => slot.shows(screenId)) &&
            _otherMonitorShowing(screenId) == null,
      );

  /// Shows [screenId] in the slot of [targetScreenId], merged with the screens
  /// already there. The workspace in view does not change.
  ///
  /// A screen is shown once: it leaves the slot that showed it, which closes
  /// when it was alone there. Another monitor left without a screen takes the
  /// first one no monitor shows, or a new one.
  void mergeScreen(ScreenId screenId, {required ScreenId targetScreenId}) {
    final target = state.screenList.firstWhereOrNull(
      (slot) => slot.shows(targetScreenId),
    );
    if (target == null || target.shows(screenId)) {
      return;
    }
    final slotCount = state.screenList.length;
    final screenList = _without(screenId)
        .map(
          (slot) => slot.shows(targetScreenId)
              ? slot.copyWith(
                  mergedScreenIds: slot.mergedScreenIds.add(screenId),
                )
              : slot,
        )
        .toIList();
    state = state.copyWith(
      screenList: screenList.length == slotCount
          ? screenList
          : _withSavedFlex(screenList),
    );
    _saveLayout();
    final owner = _otherMonitorShowing(screenId);
    if (owner != null) {
      ref.read(monitorConfigurationStateProvider(owner).notifier)
        ..removeScreenConfiguration(screenId)
        ..fillIfEmpty();
    }
  }

  /// Hides [screenId], unless it is alone in its slot.
  void unmergeScreen(ScreenId screenId) {
    final slot = state.screenList.firstWhereOrNull(
      (slot) => slot.shows(screenId),
    );
    if (slot == null || slot.mergedScreenIds.isEmpty) {
      return;
    }
    _release(screenId);
    _saveLayout();
  }

  /// Brings the workspace of [screenId] into view in its slot. Call it through
  /// `SlotNavigation`, which moves the keyboard along.
  void setActiveScreen(ScreenId screenId) {
    state = state.copyWith(
      screenList: state.screenList
          .map(
            (slot) => slot.shows(screenId)
                ? slot.copyWith(activeScreenId: screenId)
                : slot,
          )
          .toIList(),
    );
  }

  IList<ScreenConfiguration> _without(ScreenId screenId) =>
      [for (final slot in state.screenList) ?slot.without(screenId)].lock;

  void _release(ScreenId screenId) {
    state = state.copyWith(screenList: _without(screenId));
  }

  /// The other active monitor showing [screenId].
  ///
  /// Not `monitorForScreenProvider`: it watches this very provider, so reading
  /// it from here is a dependency cycle.
  MonitorId? _otherMonitorShowing(ScreenId screenId) => ref
      .read(activeMonitorIdsProvider)
      .where((otherMonitorId) => otherMonitorId != monitorId)
      .firstWhereOrNull(
        (otherMonitorId) => ref
            .read(monitorConfigurationStateProvider(otherMonitorId))
            .screenList
            .any((slot) => slot.shows(screenId)),
      );

  /// [screenList] with the split last saved for its screen count, when there
  /// is one.
  IList<ScreenConfiguration> _withSavedFlex(
    IList<ScreenConfiguration> screenList,
  ) {
    final savedFlex = state.flexForScreenCount['${screenList.length}'];
    if (savedFlex == null || savedFlex.length != screenList.length) {
      return screenList;
    }
    return [
      for (var i = 0; i < screenList.length; i++)
        screenList[i].copyWith(flex: savedFlex[i]),
    ].lock;
  }

  /// Removes [screenId] from its slot, which closes when it was alone there,
  /// without reflowing the remaining slots; Flutter normalises the leftover
  /// flex values.
  void removeScreenConfiguration(ScreenId screenId) {
    if (state.screenList.any((slot) => slot.shows(screenId))) {
      _release(screenId);
    }
  }

  void replaceScreenIdByScreenId(ScreenId screenId, ScreenId newScreenId) =>
      _mapScreens((id) => id == screenId ? newScreenId : id);

  void swapScreenIds(ScreenId screenIdA, ScreenId screenIdB) => _mapScreens(
    (id) => id == screenIdA
        ? screenIdB
        : id == screenIdB
        ? screenIdA
        : id,
  );

  void _mapScreens(ScreenId Function(ScreenId id) replace) {
    state = state.copyWith(
      screenList: state.screenList
          .map((slot) => slot.mapScreens(replace))
          .toIList(),
    );
    _saveLayout();
  }

  /// Shows [newScreenId] where this monitor shows [screenId]. The screens
  /// merged with [screenId] stay with the one that takes its place.
  ///
  /// A screen is laid out on one monitor at a time: when another monitor
  /// shows [newScreenId], that monitor takes [screenId] in exchange, so the
  /// two screens trade monitors instead of [newScreenId] appearing on both.
  void showScreenInPlaceOf(ScreenId screenId, ScreenId newScreenId) {
    if (screenId == newScreenId) {
      return;
    }
    if (state.screenList.any((slot) => slot.shows(newScreenId))) {
      swapScreenIds(screenId, newScreenId);
      return;
    }
    final owner = _otherMonitorShowing(newScreenId);
    if (owner != null) {
      ref
          .read(monitorConfigurationStateProvider(owner).notifier)
          .replaceScreenIdByScreenId(newScreenId, screenId);
    }
    replaceScreenIdByScreenId(screenId, newScreenId);
  }

  void updateFlexForConfiguration(
    ScreenConfiguration screenConfiguration,
    int flex,
  ) {
    state = state.copyWith(
      screenList: state.screenList
          .map(
            (aScreenConfiguration) =>
                aScreenConfiguration == screenConfiguration
                ? aScreenConfiguration.copyWith(flex: flex)
                : aScreenConfiguration,
          )
          .toIList(),
    );
    // Saved so the monitor gets this split back the next time it shows this
    // many screens.
    state = state.copyWith(
      flexForScreenCount: state.flexForScreenCount.add(
        '${state.screenList.length}',
        state.screenList.map((configuration) => configuration.flex).toIList(),
      ),
    );
    _saveLayout();
  }

  void setDisplayMode(ScreenDisplayMode displayMode) {
    state = state.copyWith(displayMode: displayMode);
  }
}
