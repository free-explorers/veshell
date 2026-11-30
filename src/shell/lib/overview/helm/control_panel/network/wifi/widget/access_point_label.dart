import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';

/// A network's name, followed by its band.
class AccessPointLabel extends StatelessWidget {
  const AccessPointLabel({
    required this.ssid,
    required this.frequency,
    super.key,
  });

  final String ssid;

  /// In MHz.
  final int frequency;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: ssid),
          const TextSpan(text: '   '),
          TextSpan(
            text: context.measurement(
              frequency / 1000,
              'GHz',
              decimalDigits: 1,
            ),
            style: Theme.of(context).textTheme.titleMedium!.copyWith(
              color: DefaultTextStyle.of(context).style.color!.withAlpha(128),
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
