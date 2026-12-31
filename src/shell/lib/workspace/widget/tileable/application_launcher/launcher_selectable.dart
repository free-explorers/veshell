import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';

/// An item of the launcher, in its grid or its results: what `Enter` opens
/// while [isSelected].
class LauncherSelectable extends StatelessWidget {
  const LauncherSelectable({
    required this.isSelected,
    required this.radius,
    required this.onTap,
    required this.child,
    this.onSecondaryTapUp,
    this.onLongPress,
    super.key,
  });

  final bool isSelected;
  final double radius;
  final VoidCallback onTap;
  final GestureTapUpCallback? onSecondaryTapUp;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final borderRadius = BorderRadius.circular(radius);
    return Material(
      // A light tint and an outline: it marks the `Enter` target without
      // outshouting the icons, and stays distinct from the hover fill.
      color: isSelected
          ? colorScheme.primary.withValues(alpha: 0.08)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: borderRadius,
        side: isSelected
            ? BorderSide(color: colorScheme.primary, width: 2)
            : BorderSide.none,
      ),
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        borderRadius: borderRadius,
        // The search field keeps the keyboard; the selection stands in for
        // the focus.
        canRequestFocus: false,
        onTap: onTap,
        onSecondaryTapUp: onSecondaryTapUp,
        onLongPress: onLongPress,
        child: child,
      ),
    );
  }
}

/// The keyboard selection scrolls into view, by the least scroll that reveals
/// it, through every enclosing scrollable.
void useScrollIntoView(BuildContext context, {required bool isSelected}) =>
    useEffect(() {
      if (isSelected) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            context.findRenderObject()?.showOnScreen();
          }
        });
      }
      return null;
    }, [isSelected]);
