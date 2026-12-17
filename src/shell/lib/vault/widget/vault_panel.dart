import 'package:material_ui/material_ui.dart';

/// What holds a `VaultBrowser` below a tab, over what the tile shows: a
/// raised panel, closed ([onClose]) by a click outside what belongs to
/// [tapGroup].
class VaultPanel extends StatelessWidget {
  const VaultPanel({
    required this.tapGroup,
    required this.onClose,
    required this.child,
    super.key,
  });

  final Object tapGroup;
  final VoidCallback onClose;
  final Widget child;

  static const double width = 400;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: TapRegion(
      groupId: tapGroup,
      onTapOutside: (_) => onClose(),
      // Its tooltips and menus float in an overlay of its own: one above the
      // follower cannot place them, the follower being placed only once laid
      // out.
      child: Overlay.wrap(
        alwaysSizeToContent: true,
        clipBehavior: Clip.none,
        child: Material(
          elevation: 3,
          color: Theme.of(context).colorScheme.surfaceContainer,
          clipBehavior: Clip.antiAlias,
          borderRadius: BorderRadius.circular(4),
          child: child,
        ),
      ),
    ),
  );
}
