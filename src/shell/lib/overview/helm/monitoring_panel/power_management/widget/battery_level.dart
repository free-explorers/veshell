import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/widget/battery_card.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:upower/upower.dart';

/// A battery's charge: the glyph of its level, charging or not, and the
/// percentage.
class BatteryLevel extends StatelessWidget {
  const BatteryLevel(this.device, {super.key});

  final UPowerDevice device;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: device.propertiesChanged,
    builder: (context, _) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        ShellIcon(systemBatteryIconData(device), size: 18),
        Text(context.l10n.percentValue(device.percentage)),
      ],
    ),
  );
}
