import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/widget/disk_usage_monitoring.dart';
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
    builder: (context, _) => SliderTheme(
      data: Theme.of(context).sliderTheme.copyWith(
        thumbShape: SliderComponentShape.noThumb,
        disabledActiveTrackColor: Theme.of(context).colorScheme.primary,
        trackShape: CustomSliderTrackShape(),
        trackHeight: 8,
      ),
      child: SizedBox(
        height: 24,
        child: Slider(
          value: (device.percentage / 100).clamp(0, 1),
          onChanged: null,
        ),
      ),
    ),
  );
}
