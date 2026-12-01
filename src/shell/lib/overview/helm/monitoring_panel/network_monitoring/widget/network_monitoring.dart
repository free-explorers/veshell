import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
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
    return MonitoringCard(
      icon: MdiIcons.swapVertical,
      title: context.l10n.network,
      badges: [
        MonitoringBadge(
          icon: MdiIcons.arrowDown,
          text: transferRate(context, traffic?.received ?? 0),
        ),
        MonitoringBadge(
          icon: MdiIcons.arrowUp,
          text: transferRate(context, traffic?.sent ?? 0),
          secondary: true,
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
/// less than [floor].
double trafficChartScale(
  Iterable<FlSpot> spots, {
  double floor = networkChartFloor,
}) => spots.fold(floor, (peak, spot) => math.max(peak, spot.y));

/// [spots] on the monitoring charts' `0..100` axis, [scale] at the top.
List<FlSpot> scaleTraffic(List<FlSpot> spots, double scale) => [
  for (final spot in spots) FlSpot(spot.x, spot.y / scale * 100),
];

/// A transfer rate in the unit that keeps it short: `kB/s` below a megabyte,
/// then `MB/s`, then `GB/s` (binary multiples, as the old speed readout). One
/// decimal below 10 (`0.0`, `4.3`), rounded from 10 up (`37`, `300`).
///
/// A two-digit value is led by a punctuation space (U+2008, the width of a
/// period), so `37` is as wide as `4.3` and a badge keeps its width from 0.0 to
/// 99. The unit and the decimals follow the rounded value: 9.96 reads `10`, not
/// `10.0`, and 999.6 kB/s reads `1.0 MB/s`, not `1,000 kB/s`.
String transferRate(BuildContext context, double bytesPerSecond) {
  const units = ['kB/s', 'MB/s', 'GB/s'];
  var value = bytesPerSecond / 1024;
  var unit = 0;
  while (value.round() >= 1000 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final decimals = (value * 10).round() < 100 ? 1 : 0;
  final number = NumberFormat.decimalPatternDigits(
    locale: context.l10n.localeName,
    decimalDigits: decimals,
  ).format(value);
  final twoDigits = decimals == 0 && value.round() < 100;
  return context.l10n.valueWithUnit(
    twoDigits ? '\u2008$number' : number,
    units[unit],
  );
}
