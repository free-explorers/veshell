import 'package:material_ui/material_ui.dart';

/// How much of something is used, as a bar.
class UsageBar extends StatelessWidget {
  const UsageBar({required this.value, this.color, super.key});

  /// From 0 to 1; out of them, the nearest.
  final double value;

  /// The theme's primary colour by default.
  final Color? color;

  @override
  Widget build(BuildContext context) => SliderTheme(
    data: Theme.of(context).sliderTheme.copyWith(
      thumbShape: SliderComponentShape.noThumb,
      disabledActiveTrackColor: color ?? Theme.of(context).colorScheme.primary,
      trackShape: _FullWidthTrackShape(),
      trackHeight: 8,
    ),
    child: SizedBox(
      height: 24,
      child: Slider(value: value.clamp(0, 1), onChanged: null),
    ),
  );
}

class _FullWidthTrackShape extends RoundedRectSliderTrackShape {
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    Offset offset = Offset.zero,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final trackHeight = sliderTheme.trackHeight!;
    final trackTop = offset.dy + (parentBox.size.height - trackHeight) / 2;
    return Rect.fromLTWH(
      offset.dx,
      trackTop,
      parentBox.size.width,
      trackHeight,
    );
  }
}
