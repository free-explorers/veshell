import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/upower_client.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/upower_devices.dart';
import 'package:upower/upower.dart';

part 'system_battery.g.dart';

/// The battery powering the machine, or `null` when it has none. UPower's
/// composite device when there are several, so that they count as one.
@Riverpod(keepAlive: true)
Future<UPowerDevice?> systemBattery(Ref ref) async {
  final devices = await ref.watch(upowerDevicesProvider.future);
  final batteries = devices.where(UpowerClient.isSystemBattery).toList();
  if (batteries.length < 2) return batteries.firstOrNull;
  final client = await ref.watch(upowerClientProvider.future);
  return client.displayDevice;
}
