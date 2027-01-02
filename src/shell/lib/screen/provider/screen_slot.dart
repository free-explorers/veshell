import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/model/screen_configuration.serializable.dart';
import 'package:shell/monitor/provider/active_monitor_ids.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/monitor/provider/monitor_manager.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/monitor_for_screen.dart';
import 'package:shell/screen/provider/screen_state.dart';

part 'screen_slot.g.dart';

/// The slot showing [screenId], alone or merged with others, or `null` when no
/// monitor shows it.
@Riverpod(keepAlive: true)
ScreenConfiguration? screenSlot(Ref ref, ScreenId screenId) {
  final monitorId = ref.watch(monitorForScreenProvider(screenId));
  if (monitorId == null) return null;
  final slots = ref
      .watch(monitorConfigurationStateProvider(monitorId))
      .screenList;
  for (final slot in slots) {
    if (slot.shows(screenId)) return slot;
  }
  return null;
}

/// The main screen of [screenId]'s slot, which what the merged screens share
/// belongs to; [screenId] itself when it is not merged.
@Riverpod(keepAlive: true)
ScreenId mainScreenId(Ref ref, ScreenId screenId) =>
    ref.watch(screenSlotProvider(screenId).select((slot) => slot?.screenId)) ??
    screenId;

/// The screen in view in [screenId]'s slot; [screenId] itself when it is not
/// merged.
@Riverpod(keepAlive: true)
ScreenId activeScreenId(Ref ref, ScreenId screenId) =>
    ref.watch(screenSlotProvider(screenId).select((slot) => slot?.activeId)) ??
    screenId;

/// Whether [screenId] shows in zen mode. The screens of a slot share the main
/// one's, or the panels would come and go from one to the other.
@riverpod
bool screenZenMode(Ref ref, ScreenId screenId) => ref.watch(
  screenStateProvider(
    ref.watch(mainScreenIdProvider(screenId)),
  ).select((screen) => screen.zenMode),
);

/// Whether [screenId] shows the status bar, when there is one. As zen mode, the
/// screens of a slot share the main one's.
@riverpod
bool screenShowsStatusBar(Ref ref, ScreenId screenId) => ref.watch(
  screenStateProvider(
    ref.watch(mainScreenIdProvider(screenId)),
  ).select((screen) => screen.showStatusBar),
);

/// The unplugged monitor [screenId] returns to once it is back, or `null`.
@riverpod
MonitorId? unpluggedMonitorForScreen(Ref ref, ScreenId screenId) {
  final knownMonitorIds = ref.watch(
    monitorManagerProvider.select((manager) => manager.knownMonitorIds),
  );
  final activeMonitorIds = ref.watch(activeMonitorIdsProvider);
  for (final monitorId in knownMonitorIds.difference(activeMonitorIds)) {
    final slots = ref
        .watch(monitorConfigurationStateProvider(monitorId))
        .screenList;
    if (slots.any((slot) => slot.shows(screenId))) return monitorId;
  }
  return null;
}
