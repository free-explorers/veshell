import 'package:fl_chart/fl_chart.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/network_monitoring/reader/net_dev.dart';
import 'package:shell/overview/helm/monitoring_panel/sampling/proc_files.dart';
import 'package:shell/overview/helm/monitoring_panel/sampling/provider/machine_sampler.dart';

part 'network_stats.g.dart';

/// The machine's current network traffic, in bytes per second.
typedef NetworkTraffic = ({double received, double sent});

/// Whole-machine network traffic, from the `/proc/net/dev` of each
/// [MachineSample], over the physical interfaces (see
/// [physicalNetworkInterfaces]). `null` until two readings exist, and while
/// the machine has no network interface.
///
/// Kept alive and fed from startup, like the CPU load, so the chart shows the
/// recent past when the overview opens.
@Riverpod(keepAlive: true)
class NetworkStatsState extends _$NetworkStatsState {
  ({NetworkTotals totals, DateTime takenAt, Set<String> interfaces})? _previous;

  @override
  NetworkTraffic? build() {
    ref.listen(machineSamplerProvider, (_, next) {
      final sample = next.value;
      if (sample != null) _sample(sample);
    });
    return null;
  }

  void _sample(MachineSample sample) {
    final contents = sample.netDev;
    final interfaces = sample.networkInterfaces;
    final totals = contents == null || interfaces == null
        ? null
        : parseNetDev(contents, interfaces);
    if (totals == null || interfaces == null) {
      _previous = null;
      state = null;
      return;
    }
    final previous = _previous;
    _previous = (
      totals: totals,
      takenAt: sample.takenAt,
      interfaces: interfaces,
    );
    if (previous == null) return;
    // A new set of interfaces changes what the totals add up: start over, but
    // keep the last rates for this sample so the chart stays in step with
    // the other monitoring charts.
    if (previous.interfaces.length != interfaces.length ||
        !previous.interfaces.containsAll(interfaces)) {
      final last = state;
      ref
          .read(networkChartProvider.notifier)
          .add(last?.received ?? 0, last?.sent ?? 0, slots: sample.slots);
      return;
    }
    final rates = networkRates(
      previous.totals,
      totals,
      sample.takenAt.difference(previous.takenAt),
    );
    state = rates;
    ref
        .read(networkChartProvider.notifier)
        .add(rates.received, rates.sent, slots: sample.slots);
  }
}

/// Rolling window of traffic samples (bytes per second), oldest first, like
/// the other monitoring charts. Stored raw: the card scales them to the
/// busiest sample it shows.
@Riverpod(keepAlive: true)
class NetworkChart extends _$NetworkChart {
  static const int _maxPoints = monitoringChartBufferSamples;

  @override
  ({List<FlSpot> received, List<FlSpot> sent}) build() =>
      (received: const [], sent: const []);

  /// Appends a reading for [slots] sample slots, dropping the oldest points
  /// past [_maxPoints].
  void add(double received, double sent, {int slots = 1}) {
    List<FlSpot> append(List<FlSpot> spots, double value) {
      final lastX = spots.isEmpty ? -1.0 : spots.last.x;
      final next = [
        ...spots,
        for (var slot = 1; slot <= slots; slot++) FlSpot(lastX + slot, value),
      ];
      return next.length > _maxPoints
          ? next.sublist(next.length - _maxPoints)
          : next;
    }

    state = (
      received: append(state.received, received),
      sent: append(state.sent, sent),
    );
  }
}
