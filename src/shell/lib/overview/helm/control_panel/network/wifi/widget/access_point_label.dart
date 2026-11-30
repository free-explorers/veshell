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
            text: switch (wifiBand(frequency)) {
              final band => context.measurement(
                band,
                'GHz',
                decimalDigits: band == 2.4 ? 1 : 0,
              ),
            },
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

/// The band, in GHz, of a [frequency] in MHz: 2.4, 5 or 6. A channel's own
/// frequency would round to 2.5 GHz for the upper 2.4 GHz channels.
double wifiBand(int frequency) => frequency < 3000
    ? 2.4
    : frequency < 5925
    ? 5
    : 6;
