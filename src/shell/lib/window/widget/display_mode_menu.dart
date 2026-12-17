import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_svg/svg.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/panel_tab.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:vector_graphics/vector_graphics_compat.dart'
    show RenderingStrategy;

/// The icon of a tile's display [mode], at [size].
Widget displayModeIcon(DisplayMode mode, {double size = 24}) => switch (mode) {
  DisplayMode.maximized => ShellIcon(MdiIcons.windowMaximize, size: size),
  DisplayMode.fullscreen => ShellIcon(MdiIcons.fullscreen, size: size),
  DisplayMode.game => ShellIcon(MdiIcons.controller, size: size),
  DisplayMode.floating => SvgPicture.asset(
    'assets/float-symbolic.svg',
    width: size,
    height: size,
    renderingStrategy: RenderingStrategy.raster,
  ),
};

/// The name of a tile's display [mode].
String displayModeLabel(BuildContext context, DisplayMode mode) =>
    switch (mode) {
      DisplayMode.maximized => context.l10n.maximized,
      DisplayMode.game => context.l10n.game,
      DisplayMode.fullscreen => context.l10n.fullscreen,
      DisplayMode.floating => context.l10n.floating,
    };

/// The display modes, as menu entries: the [selectedMode] checked, another
/// picked with [onSelected]. The tab's button and the tile's menu list them.
List<Widget> displayModeMenuItems(
  BuildContext context, {
  required DisplayMode selectedMode,
  required ValueChanged<DisplayMode> onSelected,
}) => [
  for (final mode in DisplayMode.values)
    MenuItemButton(
      leadingIcon: displayModeIcon(mode, size: 20),
      trailingIcon: mode == selectedMode
          ? ShellIcon(
              MdiIcons.check,
              size: 18,
              color: Theme.of(context).colorScheme.primary,
            )
          : null,
      onPressed: mode == selectedMode ? null : () => onSelected(mode),
      child: Text(displayModeLabel(context, mode)),
    ),
];

/// A selected tile's display mode, in its tab: its icon, and a click opens
/// the menu of the modes to pick another. The application launches at once,
/// without its placeholder (where the modes are too), so the tab offers them.
class DisplayModeMenuButton extends HookWidget {
  const DisplayModeMenuButton({
    required this.selectedMode,
    required this.onSelected,
    super.key,
  });

  final DisplayMode selectedMode;
  final ValueChanged<DisplayMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final controller = useMemoized(MenuController.new);
    return MenuAnchor(
      controller: controller,
      consumeOutsideTap: true,
      // Below the tab, as a menu of its own: the button sits in the middle of
      // the tab's height.
      style: const MenuStyle(alignment: AlignmentDirectional.bottomStart),
      alignmentOffset: const Offset(0, 8),
      menuChildren: displayModeMenuItems(
        context,
        selectedMode: selectedMode,
        onSelected: onSelected,
      ),
      builder: (context, controller, child) => IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: displayModeLabel(context, selectedMode),
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        icon: displayModeIcon(selectedMode, size: tabIconSize),
      ),
    );
  }
}
