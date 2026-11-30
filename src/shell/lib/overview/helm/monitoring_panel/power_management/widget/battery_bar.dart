import 'package:material_ui/material_ui.dart';
import 'package:shell/overview/helm/widget/usage_bar.dart';
import 'package:upower/upower.dart';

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
