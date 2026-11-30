import 'dart:async';
import 'dart:isolate';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/udisks_objects.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/udisks.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/space.dart';
import 'package:shell/overview/helm/monitoring_panel/sampling/proc_files.dart';

part 'volumes.g.dart';

/// How often the mounts and their space are read.
const volumeSampleInterval = Duration(seconds: 5);

/// What UDisks says in a burst (plugging a drive in) counts as one change.
const _changesDelay = Duration(milliseconds: 200);

/// The space of each of the mounted filesystems at [paths], off the UI
/// isolate: a filesystem may not answer at once.
Future<Map<String, DiskSpace>> readSpaces(List<String> paths) => Isolate.run(
  () => {
    for (final path in paths)
      if (readSpaceSync(path) case final space?) path: space,
  },
  debugName: 'DiskSpace',
);

/// The contents of `/proc/self/mountinfo`; injectable for the tests.
@riverpod
Future<String?> Function() mountInfoReader(Ref ref) =>
    () => readTextFile('/proc/self/mountinfo');

/// Reads the space of mounted filesystems; injectable for the tests.
@riverpod
Future<Map<String, DiskSpace>> Function(List<String>) spaceReader(Ref ref) =>
    readSpaces;

/// The last [Volumes], kept so that a reopened card shows them on its first
/// frame.
@Riverpod(keepAlive: true)
class VolumesCache extends _$VolumesCache {
  @override
  List<Volume> build() => const [];

  List<Volume> get volumes => state;

  set volumes(List<Volume> volumes) => state = volumes;
}

/// The machine's volumes (see [listVolumes]) and their space, read while the
/// card is shown, and as soon as UDisks says that something changed.
@riverpod
class Volumes extends _$Volumes {
  /// What UDisks last said; `null` to ask again.
  UdisksObjects? _objects;
  int _samples = 0;

  @override
  List<Volume> build() {
    Timer? delay;
    final subscription = ref.watch(udisksServiceProvider).changes.listen((_) {
      delay?.cancel();
      delay = Timer(_changesDelay, () {
        _objects = null;
        unawaited(_sample().catchError((Object _) {}));
      });
    }, onError: (Object _) {});
    final cancel = startPolling(volumeSampleInterval, _sample);
    ref.onDispose(() {
      delay?.cancel();
      cancel();
      unawaited(subscription.cancel());
    });
    return ref.read(volumesCacheProvider);
  }

  Future<void> _sample() async {
    final sample = ++_samples;
    final readMounts = ref.read(mountInfoReaderProvider);
    final readSpace = ref.read(spaceReaderProvider);
    var objects = _objects;
    if (objects == null) {
      try {
        objects = await ref.read(udisksServiceProvider).read();
        if (!ref.mounted) return;
        if (sample == _samples) _objects = objects;
      } on Object catch (_) {
        // No UDisks: what is mounted is known without it.
        objects = const UdisksObjects();
      }
    }
    final volumes = listVolumes(parseMounts(await readMounts() ?? ''), objects);
    final spaces = await readSpace([
      for (final volume in volumes) ?volume.mountPoint,
    ]);
    // A later reading started since: its answer is the one to show.
    if (!ref.mounted || sample != _samples) return;
    state = [
      for (final volume in volumes) volume.withSpace(spaces[volume.mountPoint]),
    ];
    ref.read(volumesCacheProvider.notifier).volumes = state;
  }
}
