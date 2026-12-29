import 'package:material_ui/material_ui.dart';

/// The color of what is on among the launcher's options: the selected display
/// mode, a switch, the grid's filter.
class OptionFill extends StatelessWidget {
  const OptionFill({required this.isOn, required this.child, super.key});

  final bool isOn;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    clipBehavior: Clip.antiAlias,
    shape: const StadiumBorder(),
    color: isOn
        ? Theme.of(context).colorScheme.primaryContainer
        : Colors.transparent,
    child: child,
  );
}
