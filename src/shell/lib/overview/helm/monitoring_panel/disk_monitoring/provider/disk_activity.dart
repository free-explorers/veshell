import 'package:fl_chart/fl_chart.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/disk_stats.dart';
import 'package:shell/overview/helm/monitoring_panel/sampling/proc_files.dart';
import 'package:shell/overview/helm/monitoring_panel/sampling/provider/machine_sampler.dart';

part 'disk_activity.g.dart';

/// Bytes per second read and written.
typedef DiskRates = ({double read, double written});

/// The rates between two readings [elapsed] apart. A counter that went down
/// (a disk that came back) gives `0` rather than a negative rate.
DiskRates diskRates(DiskTotals previous, DiskTotals current, Duration elapsed) {
  final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
  if (seconds <= 0) return (read: 0, written: 0);
  double rate(int before, int after) =>
      after < before ? 0 : (after - before) / seconds;
  return (
    read: rate(previous.read, current.read),
    written: rate(previous.written, current.written),
  );
}

/// What the machine's disks read and write, from the `/proc/diskstats` of
/// each [MachineSample], over the physical disks (see [physicalDisks]).
/// `null` until two readings exist, and without a disk.
///
/// Kept alive and fed from startup, like the CPU load, so the chart shows the
/// recent past when the overview opens.
@Riverpod(keepAlive: true)
class DiskActivity extends _$DiskActivity {
  ({DiskTotals totals, DateTime takenAt, Set<String> disks})? _previous;

  @override
  DiskRates? build() {
    ref.listen(machineSamplerProvider, (_, next) {
      final sample = next.value;
      if (sample != null) _sample(sample);
    });
    return null;
  }

  void _sample(MachineSample sample) {
    final contents = sample.diskStats;
    final disks = sample.disks;
    final totals = contents == null || disks == null
        ? null
        : parseDiskStats(contents, disks);
    if (totals == null || disks == null) {
      _previous = null;
      state = null;
      return;
    }
    final previous = _previous;
    _previous = (totals: totals, takenAt: sample.takenAt, disks: disks);
    if (previous == null) return;
    // Another set of disks changes what the totals add up: start over, but
    // keep the last rates for this sample so the chart stays in step with the
    // other ones.
    final isSameSet =
        previous.disks.length == disks.length &&
        previous.disks.containsAll(disks);
    if (isSameSet) {
      state = diskRates(
        previous.totals,
        totals,
        sample.takenAt.difference(previous.takenAt),
      );
    }
    ref
        .read(diskChartProvider.notifier)
        .add(state?.read ?? 0, state?.written ?? 0, slots: sample.slots);
  }
}

/// Rolling window of [DiskActivity] samples, oldest first, like the other
/// monitoring charts. Stored raw: the card scales them to the busiest one.
@Riverpod(keepAlive: true)
class DiskChart extends _$DiskChart {
  @override
  ({List<FlSpot> read, List<FlSpot> written}) build() =>
      (read: const [], written: const []);

  /// Appends a reading for [slots] sample slots, dropping the oldest points.
  void add(double read, double written, {int slots = 1}) {
    List<FlSpot> append(List<FlSpot> spots, double value) {
      final lastX = spots.isEmpty ? -1.0 : spots.last.x;
      final next = [
        ...spots,
        for (var slot = 1; slot <= slots; slot++) FlSpot(lastX + slot, value),
      ];
      return next.length > monitoringChartBufferSamples
          ? next.sublist(next.length - monitoringChartBufferSamples)
          : next;
    }

    state = (
      read: append(state.read, read),
      written: append(state.written, written),
    );
  }
}
