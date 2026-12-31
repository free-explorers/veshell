import 'package:material_ui/material_ui.dart';

/// The plate, as large as an icon of [size], that a smaller mark ([child]) is
/// centered on to line up with the icons beside it.
class IconPlate extends StatelessWidget {
  const IconPlate({required this.size, required this.child, super.key});

  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(size * 0.22),
    ),
    child: Center(child: child),
  );
}
