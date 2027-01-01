import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/window/model/launch_burst_timing.serializable.dart';

part 'launch_burst_timing_state.g.dart';

/// How far apart the windows and titles of each application's launches come,
/// measured on this machine: how long its next launch bursts wait before they settle.
@Riverpod(keepAlive: true)
@JsonPersist()
class LaunchBurstTimingState extends _$LaunchBurstTimingState {
  String get persistKey => 'launch_burst_timing';

  @override
  LaunchBurstTiming build() {
    // Without the storage (a widget test), nothing is known nor saved.
    final storage = ref.watch(persistentStorageStateProvider).value;
    if (storage != null) {
      persist(
        storage,
        key: persistKey,
        options: const StorageOptions(
          cacheTime: StorageCacheTime.unsafe_forever,
        ),
      );
    }
    return stateOrNull ?? const LaunchBurstTiming();
  }

  /// How long a launch of [appId] must stay quiet before its burst settles.
  Duration settleWaitFor(String appId, {required bool alreadyRunning}) =>
      state.settleWait(appId, alreadyRunning: alreadyRunning);

  /// Records [gap], the longest one of a launch of [appId].
  void recordGap(String appId, Duration gap, {required bool alreadyRunning}) =>
      state = state.withGap(appId, gap, alreadyRunning: alreadyRunning);
}
