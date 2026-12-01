import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/overview/helm/monitoring_panel/cpu_monitoring/widget/cpu_monitoring.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/widget/disk_monitoring.dart';
import 'package:shell/overview/helm/monitoring_panel/gpu_monitoring/provider/gpu_device.dart';
import 'package:shell/overview/helm/monitoring_panel/gpu_monitoring/widget/gpu_monitoring.dart';
import 'package:shell/overview/helm/monitoring_panel/memory_monitoring/widget/memory_monitoring.dart';
import 'package:shell/overview/helm/monitoring_panel/network_monitoring/provider/network_stats.dart';
import 'package:shell/overview/helm/monitoring_panel/network_monitoring/widget/network_monitoring.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/system_battery.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/widget/battery_card.dart';
import 'package:shell/overview/helm/monitoring_panel/sampling/provider/machine_sampler.dart';
import 'package:shell/overview/helm/widget/helm_card_anchor.dart';
import 'package:shell/overview/helm/widget/panel_column.dart';
import 'package:shell/overview/model/helm_card.dart';

/// The monitoring cards: the machine's battery (when it has one), CPU, memory,
/// GPU (when a supported card is present), network traffic (when there is a network
/// interface) and disk.
///
/// The cards are grouped in a [Column] with the shared [panelGap] so they keep
/// the same spacing as any other card in the panel.
///
/// While the section is mounted the charts are sampled at the full rate (see
/// [monitoringOnScreenProvider]).
Widget monitoringSection(WidgetRef ref) {
  ref.watch(monitoringOnScreenProvider);
  return Column(
    mainAxisSize: MainAxisSize.min,
    spacing: panelGap,
    children: [
      if (ref.watch(systemBatteryProvider).value case final battery?)
        HelmCardAnchor(card: HelmCard.battery, child: BatteryCard(battery)),
      const CpuMonitoringWidget(),
      const MemoryMonitoringWidget(),
      if (ref.watch(gpuDeviceProvider) != null) const GpuMonitoringWidget(),
      if (ref.watch(networkStatsStateProvider) != null)
        const NetworkMonitoringWidget(),
      const DiskMonitoringWidget(),
    ],
  );
}
