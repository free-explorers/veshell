import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/widget/battery_bar.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/widget/power_profile_selector.dart';
import 'package:shell/overview/helm/monitoring_panel/widget/monitoring_card.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:upower/upower.dart';

/// The machine's battery: its charge, what it is doing and for how long, and
/// the power it takes or gives, with the power profile that weighs on them.
/// What is attached to the machine is the
/// Devices card's.
class BatteryCard extends StatelessWidget {
  const BatteryCard(this.device, {super.key});

  final UPowerDevice device;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder(
      stream: device.propertiesChanged,
      builder: (context, _) {
        final status = batteryStatus(context, device);
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ShellIcon(
                      systemBatteryIconData(device),
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.l10n.battery,
                            style: theme.textTheme.titleLarge,
                          ),
                          if (status.isNotEmpty)
                            Text(
                              status,
                              style: theme.textTheme.labelSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    MonitoringBadge(
                      text: context.l10n.percentValue(
                        device.percentage.round(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: BatteryBar(device),
                ),
                const PowerProfileSelector(),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// What the battery is doing: "2 h 10 min left · 8.4 W".
///
/// UPower has no time until it has seen the battery work for a while, and no
/// rate at rest: what it does not know is left out.
String batteryStatus(BuildContext context, UPowerDevice device) {
  final l10n = context.l10n;
  String duration(int seconds) {
    final minutes = (seconds / 60).round();
    return [
      if (minutes >= 60) context.measurement(minutes ~/ 60, 'h'),
      if (minutes < 600 && minutes % 60 != 0 || minutes < 60)
        context.measurement(minutes % 60, 'min'),
    ].join(' ');
  }

  final state = device.state;
  final timeToFull = state == UPowerDeviceState.charging
      ? device.timeToFull
      : 0;
  final timeToEmpty = state == UPowerDeviceState.discharging
      ? device.timeToEmpty
      : 0;
  return [
    if (state == UPowerDeviceState.fullyCharged)
      l10n.batteryFull
    else if (timeToFull > 0)
      l10n.batteryTimeToFull(duration(timeToFull))
    else if (state == UPowerDeviceState.charging)
      l10n.batteryCharging
    else if (timeToEmpty > 0)
      l10n.batteryTimeLeft(duration(timeToEmpty)),
    if ((state == UPowerDeviceState.charging ||
            state == UPowerDeviceState.discharging) &&
        device.energyRate >= 0.1)
      context.measurement(device.energyRate, 'W', decimalDigits: 1),
  ].join(' · ');
}

/// The glyph of the battery [device]'s charge level and charging state.
IconData systemBatteryIconData(UPowerDevice device) {
  final isCharging = device.state == UPowerDeviceState.charging;
  if (isCharging) {
    return switch (device.percentage) {
      >= 90 => MdiIcons.batteryCharging100,
      >= 80 => MdiIcons.batteryCharging90,
      >= 70 => MdiIcons.batteryCharging80,
      >= 60 => MdiIcons.batteryCharging70,
      >= 50 => MdiIcons.batteryCharging60,
      >= 40 => MdiIcons.batteryCharging50,
      >= 30 => MdiIcons.batteryCharging40,
      >= 20 => MdiIcons.batteryCharging30,
      >= 10 => MdiIcons.batteryCharging20,
      _ => MdiIcons.batteryCharging10,
    };
  }
  return switch (device.percentage) {
    >= 90 => MdiIcons.battery,
    >= 80 => MdiIcons.battery90,
    >= 70 => MdiIcons.battery80,
    >= 60 => MdiIcons.battery70,
    >= 50 => MdiIcons.battery60,
    >= 40 => MdiIcons.battery50,
    >= 30 => MdiIcons.battery40,
    >= 20 => MdiIcons.battery30,
    >= 10 => MdiIcons.battery20,
    _ => MdiIcons.battery10,
  };
}
