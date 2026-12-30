import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/native_app/native_application.dart' show TabProgress;
import 'package:shell/shared/widget/ellipsized_text.dart';
import 'package:shell/shared/widget/panel_tab.dart' show tabIconSize;
import 'package:shell/shared/widget/saturation_filter.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/widget/tab_label.dart';

/// What a tab shows: an icon, a title and its buttons, the last of which
/// closes it. The same in a workspace's panel and in a tile's dialog area,
/// whatever the tab stands for (see `ApplicationTileTab`, `DialogWindowTab`).
///
/// Its colors are the theme's. It is put in a [TileTabButton], which selects
/// it and opens its menu.
class TileTab extends HookWidget {
  const TileTab({
    required this.icon,
    required this.title,
    required this.isSelected,
    required this.onClose,
    this.badge,
    this.isRunning = true,
    this.progress,
    this.onIconTap,
    this.controls,
    this.controlsWidth,
    this.actions = const [],
    super.key,
  });

  final Widget icon;
  final String title;
  final bool isSelected;
  final VoidCallback onClose;

  /// Over the icon's corner: one of the icons in a disc.
  final IconData? badge;

  /// Dimmed otherwise.
  final bool isRunning;

  /// Rings the icon.
  final TabProgress? progress;

  /// A click on the icon, which is part of the tab without.
  final VoidCallback? onIconTap;

  /// In place of the title, both as wide as [controlsWidth] when given (see
  /// [TabLabel]).
  final Widget? controls;
  final double? controlsWidth;

  /// Before the button that closes it, right after the title.
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final isHovered = useState(false);
    return GestureDetector(
      onTertiaryTapUp: (_) => onClose(),
      child: MouseRegion(
        onEnter: (event) => isHovered.value = true,
        onExit: (event) => isHovered.value = false,
        // The whole tab shows a cut title in full on hover.
        child: EllipsizedText(
          title,
          builder: (context, label) => Padding(
            padding: const EdgeInsets.only(left: 16, right: 8),
            child: Opacity(
              opacity: isRunning ? 1 : 0.7,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _TabIcon(
                      onTap: onIconTap,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned.fill(
                            child: SaturationFilter(
                              saturation: isRunning ? 1 : 0,
                              child: icon,
                            ),
                          ),
                          if (progress case final progress?)
                            Positioned(
                              left: -4,
                              top: -4,
                              right: -4,
                              bottom: -4,
                              child: CircularProgressIndicator(
                                value: progress.value,
                                strokeWidth: 2,
                              ),
                            ),
                          if (badge case final badge?)
                            Positioned(
                              right: -6,
                              bottom: -6,
                              child: _TabBadge(icon: badge),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: TabLabel(
                        title: label,
                        controls: controls,
                        width: controlsWidth,
                      ),
                    ),
                    ...actions,
                    SizedBox(
                      width: 32,
                      child: isSelected || isHovered.value
                          ? TileTabAction(
                              icon: MdiIcons.close,
                              onPressed: onClose,
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A mark over the corner of a [TileTab]'s icon: [icon] is a disc, its drawing
/// cut out of it.
class _TabBadge extends StatelessWidget {
  const _TabBadge({required this.icon});

  final IconData icon;

  static const _size = 18.0;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Stack(
      alignment: Alignment.center,
      children: [
        // Behind what is cut out, not the application's icon: short of the
        // disc's edge, which is at a twelfth of the icon.
        SizedBox.square(
          dimension: _size * 3 / 4,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer,
              shape: BoxShape.circle,
            ),
          ),
        ),
        ShellIcon(icon, size: _size, color: colorScheme.onPrimaryContainer),
      ],
    );
  }
}

/// A button of a [TileTab].
class TileTabAction extends StatelessWidget {
  const TileTabAction({
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.color,
    super.key,
  });

  final IconData icon;
  final VoidCallback onPressed;
  final String? tooltip;

  /// When not the tab's.
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 32,
    child: IconButton(
      visualDensity: VisualDensity.compact,
      color: color,
      iconSize: tabIconSize,
      tooltip: tooltip,
      onPressed: onPressed,
      icon: ShellIcon(icon, size: tabIconSize),
    ),
  );
}

/// The button a tab is: a click selects it, a secondary click or a long press
/// opens its menu.
class TileTabButton extends HookWidget {
  const TileTabButton({
    required this.onTap,
    required this.menuChildren,
    required this.child,
    this.takesFocus = true,
    super.key,
  });

  final VoidCallback? onTap;
  final List<Widget> menuChildren;
  final Widget child;

  /// Whether the tab and its buttons are in the focus order. Its menu always
  /// is.
  final bool takesFocus;

  @override
  Widget build(BuildContext context) {
    final menuController = useMemoized(MenuController.new);
    final openMenu = menuChildren.isEmpty ? null : menuController.open;
    return InkWell(
      mouseCursor: WidgetStateMouseCursor.clickable,
      canRequestFocus: takesFocus,
      onTap: onTap,
      onLongPress: openMenu,
      onSecondaryTap: openMenu,
      child: MenuAnchor(
        controller: menuController,
        // The workspace hosts a local Overlay for notification popups;
        // keep the tile context menu on the root overlay so it is not
        // clipped by the workspace.
        useRootOverlay: true,
        menuChildren: menuChildren,
        child: ExcludeFocus(excluding: !takesFocus, child: child),
      ),
    );
  }
}

/// A tab's icon, 24 × 24. With [onTap] (a Browser page's selected tab), a
/// click on it acts (the address entry) and does not count as a click
/// outside that entry; without, it is part of the tab.
class _TabIcon extends StatelessWidget {
  const _TabIcon({required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final icon = SizedBox(height: 24, width: 24, child: child);
    final onTap = this.onTap;
    if (onTap == null) {
      return icon;
    }
    return TextFieldTapRegion(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(onTap: onTap, child: icon),
      ),
    );
  }
}
