import 'package:material_ui/material_ui.dart';

/// How long an option of the launcher takes to turn on or off; none for who
/// asked for no animations.
Duration optionDuration(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : Durations.short4;

/// The color of what is on among the launcher's options: the selected display
/// mode, a switch, the grid's filter. It fades in and out.
class OptionFill extends StatelessWidget {
  const OptionFill({
    required this.isOn,
    required this.child,
    this.offColor,
    super.key,
  });

  final bool isOn;

  /// The color of what is off; none by default.
  final Color? offColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primaryContainer;
    return TweenAnimationBuilder(
      tween: ColorTween(
        end: isOn ? color : offColor ?? color.withValues(alpha: 0),
      ),
      duration: optionDuration(context),
      curve: Easing.standard,
      builder: (context, color, child) => Material(
        clipBehavior: Clip.antiAlias,
        shape: const StadiumBorder(),
        color: color,
        child: child,
      ),
      child: child,
    );
  }
}
