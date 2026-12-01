import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_node.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/usage_scan.dart';

part 'volume_usages.g.dart';

/// How long a measure is shown without taking another one.
const volumeUsageAge = Duration(minutes: 10);

/// Measures a volume (see [scanUsage]); injectable for the tests.
@Riverpod(keepAlive: true)
Stream<UsageNode> Function(String mountPoint, int used) usageScanner(Ref ref) =>
    scanUsage;

/// What takes the space of the volumes, by their id.
///
/// Reading a whole volume may take minutes, so a measure goes on once its
/// list is closed, and lasts.
@Riverpod(keepAlive: true)
class VolumeUsages extends _$VolumeUsages {
  final _scans = <String, StreamSubscription<UsageNode>>{};

  @override
  IMap<String, VolumeUsage> build() {
    ref.onDispose(() {
      for (final scan in _scans.values) {
        unawaited(scan.cancel());
      }
      _scans.clear();
    });
    return const IMapConst({});
  }

  /// Measures [volume] unless it was lately.
  void open(Volume volume) {
    final measuredAt = state[volume.id]?.measuredAt;
    if (measuredAt == null ||
        DateTime.now().difference(measuredAt) > volumeUsageAge) {
      measure(volume);
    }
  }

  /// Measures [volume], unless it is being. The last measure shows until
  /// this one is complete.
  void measure(Volume volume) {
    final id = volume.id;
    final mountPoint = volume.mountPoint;
    if (mountPoint == null || _scans.containsKey(id)) return;
    final known = state[id]?.measuredAt == null ? null : state[id];
    UsageNode? tree;
    var hasFailed = false;
    state = state.add(
      id,
      VolumeUsage(
        tree: known?.tree,
        measuredAt: known?.measuredAt,
        isMeasuring: true,
      ),
    );
    _scans[id] = ref
        .read(usageScannerProvider)(mountPoint, volume.space?.used ?? 0)
        .listen(
          (node) {
            tree = node;
            if (known != null) return;
            state = state.add(id, VolumeUsage(tree: node, isMeasuring: true));
          },
          onError: (Object _) => hasFailed = true,
          onDone: () {
            unawaited(_scans.remove(id)?.cancel());
            state = state.add(
              id,
              hasFailed || tree == null
                  ? VolumeUsage(
                      tree: known?.tree,
                      measuredAt: known?.measuredAt,
                      hasFailed: true,
                    )
                  : VolumeUsage(tree: tree, measuredAt: DateTime.now()),
            );
          },
        );
  }

  /// Stops measuring the volume [id], which is about to be unmounted: what
  /// is being read keeps it busy.
  Future<void> release(String id) async {
    final scan = _scans.remove(id);
    if (scan == null) return;
    final known = state[id];
    state = known?.measuredAt == null
        ? state.remove(id)
        : state.add(
            id,
            VolumeUsage(tree: known!.tree, measuredAt: known.measuredAt),
          );
    await scan.cancel();
  }
}
