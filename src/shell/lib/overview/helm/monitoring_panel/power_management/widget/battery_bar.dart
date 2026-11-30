import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/widget/usage_bar.dart';
import 'package:upower/upower.dart';

/// A battery's charge, as text.
class BatteryPercentage extends StatelessWidget {
  const BatteryPercentage(this.device, {super.key});

  final UPowerDevice device;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: device.propertiesChanged,
    builder: (context, _) => Text(context.l10n.percentValue(device.percentage)),
  );
}

/// A battery's charge, as a bar.
class BatteryBar extends StatelessWidget {
  const BatteryBar(this.device, {super.key});

  final UPowerDevice device;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: device.propertiesChanged,
    builder: (context, _) => UsageBar(value: device.percentage / 100),
  );
}
