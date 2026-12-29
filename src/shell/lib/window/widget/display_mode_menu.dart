import 'package:flutter_svg/svg.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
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
/// picked with [onSelected]. The menu of the
/// tile's tab lists them.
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

/// Whether a tile stays once its application is closed, as a menu entry.
class PersistentMenuItem extends StatelessWidget {
  const PersistentMenuItem({
    required this.persistent,
    required this.onChanged,
    super.key,
  });

  final bool persistent;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => MenuItemButton(
    leadingIcon: ShellIcon(persistent ? MdiIcons.pin : MdiIcons.pinOff),
    trailingIcon: persistent
        ? ShellIcon(
            MdiIcons.check,
            size: 18,
            color: Theme.of(context).colorScheme.primary,
          )
        : null,
    onPressed: () => onChanged(!persistent),
    child: Text(context.l10n.persistentTile),
  );
}
