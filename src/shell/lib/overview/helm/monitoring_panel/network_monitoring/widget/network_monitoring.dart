import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/network_monitoring/provider/network_stats.dart';
import 'package:shell/overview/helm/monitoring_panel/widget/monitoring_card.dart';

/// The smallest traffic the chart spans, in bytes per second: below it, an
/// idle connection's background chatter stays a flat line instead of filling
/// the card.
const networkChartFloor = 64 * 1024.0;

/// The network traffic card: download (filled) and upload (line) over the
/// last minute, scaled to the busiest sample shown, with the current speeds
/// as badges. Absent while the machine has no network interface.
class NetworkMonitoringWidget extends ConsumerWidget {
  const NetworkMonitoringWidget({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final traffic = ref.watch(networkStatsStateProvider);
    final chart = ref.watch(networkChartProvider);
    final scale = trafficChartScale([...chart.received, ...chart.sent]);
    final colors = Theme.of(context).colorScheme;
    final widest = widestTransferRates(context);
    return MonitoringCard(
      icon: MdiIcons.swapVertical,
      title: context.l10n.network,
      badges: [
        MonitoringBadge(
          icon: MdiIcons.arrowDown,
          text: transferRate(context, traffic?.received ?? 0),
          widest: widest,
        ),
        MonitoringBadge(
          icon: MdiIcons.arrowUp,
          text: transferRate(context, traffic?.sent ?? 0),
          secondary: true,
          widest: widest,
        ),
      ],
      series: [
        MonitoringSeries(
          spots: scaleTraffic(chart.received, scale),
          color: colors.primary,
          filled: true,
        ),
        MonitoringSeries(
          spots: scaleTraffic(chart.sent, scale),
          color: colors.tertiary,
        ),
      ],
    );
  }
}

/// The traffic the chart's top stands for: the busiest of [spots], and never
/// less than [networkChartFloor].
double trafficChartScale(Iterable<FlSpot> spots) =>
    spots.fold(networkChartFloor, (peak, spot) => math.max(peak, spot.y));

/// [spots] on the monitoring charts' `0..100` axis, [scale] at the top.
List<FlSpot> scaleTraffic(List<FlSpot> spots, double scale) => [
  for (final spot in spots) FlSpot(spot.x, spot.y / scale * 100),
];

/// The longest rates [transferRate] writes: three digits (it moves to the next
/// unit at 1000), in each unit. A rate badge as wide as the widest keeps its
/// size whatever the traffic.
List<String> widestTransferRates(BuildContext context) => [
  for (final unit in _transferRateUnits) context.measurement(888, unit),
];

const _transferRateUnits = ['kB/s', 'MB/s', 'GB/s'];

/// A transfer rate in the unit that keeps it short: `kB/s` below a megabyte,
/// then `MB/s`, then `GB/s` (binary multiples, as the old speed readout).
String transferRate(BuildContext context, double bytesPerSecond) {
  const units = _transferRateUnits;
  var value = bytesPerSecond / 1024;
  var unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return context.measurement(
    value,
    units[unit],
    decimalDigits: value < 10 && value > 0 ? 1 : 0,
  );
}
