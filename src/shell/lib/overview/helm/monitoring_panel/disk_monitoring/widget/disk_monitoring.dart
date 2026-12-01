import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/disk_activity.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volumes.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/widget/volume_row.dart';
import 'package:shell/overview/helm/monitoring_panel/network_monitoring/widget/network_monitoring.dart';
import 'package:shell/overview/helm/monitoring_panel/widget/monitoring_card.dart';

/// The smallest rate the chart spans, in bytes per second: below it, the
/// background writes of an idle machine stay a flat line.
const diskChartFloor = 1024 * 1024.0;

/// The disks card: what they read (filled) and write (line) over the last
/// minute, with the current speeds as badges, and the volumes with their
/// space.
class DiskMonitoringWidget extends ConsumerWidget {
  const DiskMonitoringWidget({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rates = ref.watch(diskActivityProvider);
    final chart = ref.watch(diskChartProvider);
    final scale = trafficChartScale([
      ...chart.read,
      ...chart.written,
    ], floor: diskChartFloor);
    final colors = Theme.of(context).colorScheme;
    return MonitoringCard(
      icon: MdiIcons.harddisk,
      title: context.l10n.disks,
      badges: [
        MonitoringBadge(
          icon: MdiIcons.bookOpenVariant,
          tooltip: context.l10n.diskRead,
          text: transferRate(context, rates?.read ?? 0),
        ),
        MonitoringBadge(
          icon: MdiIcons.pencil,
          tooltip: context.l10n.diskWritten,
          text: transferRate(context, rates?.written ?? 0),
          secondary: true,
        ),
      ],
      series: [
        MonitoringSeries(
          spots: scaleTraffic(chart.read, scale),
          color: colors.primary,
          filled: true,
        ),
        MonitoringSeries(
          spots: scaleTraffic(chart.written, scale),
          color: colors.tertiary,
        ),
      ],
      body: const VolumeList(),
    );
  }
}

/// The machine's volumes, one row each.
class VolumeList extends ConsumerWidget {
  const VolumeList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final volumes = ref.watch(volumesProvider);
    if (volumes.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final volume in volumes)
            VolumeRow(volume, key: ValueKey(volume.id)),
        ],
      ),
    );
  }
}
