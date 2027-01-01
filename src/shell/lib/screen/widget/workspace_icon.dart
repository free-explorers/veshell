import 'dart:math' as math;

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/capture/widget/hidden_from_captures.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/monitor_for_screen.dart';
import 'package:shell/screen/provider/screen_label.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/screen/provider/workspace_display_mode.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

/// The side of a workspace icon, in logical pixels.
const double workspaceIconSize = 24;

/// The icon of a workspace button, following the `theme.workspaceIcon`
/// setting, unless the workspace has a fixed category.
class WorkspaceIcon extends ConsumerWidget {
  const WorkspaceIcon({required this.workspaceId, super.key});
  final WorkspaceId workspaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final displayMode = ref.watch(currentWorkspaceDisplayModeProvider);
    final workspaceState = ref.watch(workspaceStateProvider(workspaceId));

    // Each tile by what its icon shows: a native application's may be its own
    // (a page's icon).
    var icons = <_TileIcon>[
      for (final windowId in workspaceState.applicationTiles)
        _privateIcon(ref, windowId) ??
            ref.watch(applicationTileStateProvider(windowId).select(_tileIcon)),
    ];
    // Several sites are Web.
    if (displayMode == WorkspaceDisplayMode.hybrid &&
        icons.toSet().length > 1) {
      icons = [for (final icon in icons) _TileIcon(icon.appId, null)];
    }

    // An empty workspace is a screen's "+", whatever it was before.
    if (icons.isEmpty) return const ShellIcon(MdiIcons.plus);
    final forcedCategory = workspaceState.forcedCategory;
    if (forcedCategory != null) return CategoryIcon(category: forcedCategory);

    // It would name the application of a private tile, or its category.
    final hasPrivate = workspaceState.applicationTiles
        .map(
          (windowId) => ref.watch(
            applicationTileStateProvider(windowId).select((w) => w.private),
          ),
        )
        .toList()
        .contains(true);

    final rankedIcons = rankApplications(icons);
    final hasOneApplication =
        icons.map((icon) => icon.appId).toSet().length == 1;
    Widget applicationIcon() => SplitIcon(
      children: [
        for (final icon in rankedIcons.take(SplitIcon.maxShares)) icon.build(),
      ],
    );

    final icon = switch (displayMode) {
      WorkspaceDisplayMode.hybrid =>
        hasOneApplication || workspaceState.category == null
            ? applicationIcon()
            : CategoryIcon(category: workspaceState.category!),
      WorkspaceDisplayMode.category => CategoryIcon(
        category: workspaceState.category ?? WorkspaceCategory.System,
      ),
      WorkspaceDisplayMode.application => applicationIcon(),
    };
    return HiddenFromCaptures(hidden: hasPrivate, child: icon);
  }
}

/// What stands for [tile] in its workspace's icon: its application, or what a
/// native application's tile shows instead.
_TileIcon _tileIcon(ApplicationTile tile) =>
    _TileIcon(tile.properties.appId, tile.native?.state);

/// What stands for tile [windowId] if it is private and shows an icon that
/// nothing saves. The workspace's icon is hidden from captures then.
_TileIcon? _privateIcon(WidgetRef ref, ApplicationTileId windowId) {
  final (appId, state) = ref.watch(
    applicationTileStateProvider(windowId).select(
      (tile) => (
        tile.properties.appId,
        tile.private && tile.isOpen ? tile.native?.state : null,
      ),
    ),
  );
  final data = state == null
      ? null
      : nativeApplicationOf(state).privateIcon(ref, windowId);
  return data == null ? null : _TileIcon.private(appId, data);
}

/// Two tiles whose icons show the same are equal.
@immutable
class _TileIcon {
  _TileIcon(this.appId, NativeState? state)
    : key = state == null ? null : nativeApplicationOf(state).iconKey(state),
      _state = state,
      _isPrivate = false;

  /// An icon given as [data], which has no file.
  const _TileIcon.private(this.appId, String data)
    : key = data,
      _state = null,
      _isPrivate = true;

  final String appId;

  /// See [NativeApplication.iconKey]; the icon itself for a private tile's.
  final String? key;
  final NativeState? _state;
  final bool _isPrivate;

  Widget build() {
    if (key case final data? when _isPrivate) {
      return AppIconByData(data: data);
    }
    final state = _state;
    return (state == null || key == null
            ? null
            : nativeApplicationOf(state).icon(state)) ??
        AppIconById(id: appId);
  }

  @override
  bool operator ==(Object other) =>
      other is _TileIcon && other.appId == appId && other.key == key;

  @override
  int get hashCode => Object.hash(appId, key);
}

/// The distinct elements of [icons], the most present first; those present as
/// often keep the order they first appear in.
List<T> rankApplications<T>(List<T> icons) {
  final countMap = <T, int>{};
  for (final icon in icons) {
    countMap.update(icon, (count) => count + 1, ifAbsent: () => 1);
  }
  // A map iterates in insertion order, so the index breaks the ties.
  final distinct = countMap.keys.toList();
  return [...distinct]..sort((a, b) {
    final byCount = countMap[b]! - countMap[a]!;
    return byCount != 0 ? byCount : distinct.indexOf(a) - distinct.indexOf(b);
  });
}

/// Shares a square icon between up to [maxShares] icons, each drawn at full
/// size and showing only the part of itself that falls in its share: the
/// left and right halves for two, three wedges of a disc for three (the
/// first on top), the quarters for four, in reading order.
class SplitIcon extends StatelessWidget {
  const SplitIcon({
    required this.children,
    this.size = workspaceIconSize,
    super.key,
  });

  static const int maxShares = 4;

  /// The icons, the one given the first share first; past [maxShares], the
  /// rest are not shown.
  final List<Widget> children;
  final double size;

  @override
  Widget build(BuildContext context) {
    final shown = children.take(maxShares).toList();
    return SizedBox.square(
      dimension: size,
      child: shown.length <= 1
          ? (shown.isEmpty ? null : shown.single)
          : Stack(
              fit: StackFit.expand,
              children: [
                for (final (index, child) in shown.indexed)
                  ClipPath(
                    clipper: SplitIconShareClipper(
                      index: index,
                      count: shown.length,
                    ),
                    child: child,
                  ),
              ],
            ),
    );
  }
}

/// The share [index] of a [SplitIcon] split [count] ways.
class SplitIconShareClipper extends CustomClipper<Path> {
  const SplitIconShareClipper({required this.index, required this.count});

  final int index;
  final int count;

  /// The gap between two shares, relative to the icon's side.
  static const double gapRatio = 1 / 12;

  @override
  Path getClip(Size size) {
    final side = size.shortestSide;
    final gap = side * gapRatio;
    final half = (side - gap) / 2;
    final far = (side + gap) / 2;
    switch (count) {
      case 2:
        return Path()
          ..addRect(Rect.fromLTWH(index == 0 ? 0 : far, 0, half, side));
      case 3:
        return _wedge(Offset(side / 2, side / 2), side / 2, gap);
      default:
        return Path()..addRect(
          Rect.fromLTWH(
            index.isEven ? 0 : far,
            index < 2 ? 0 : far,
            half,
            half,
          ),
        );
    }
  }

  Path _wedge(Offset center, double radius, double gap) {
    const sweep = 2 * math.pi / 3;
    // The first wedge is centered on the top, the others follow clockwise.
    final start = -math.pi / 2 - sweep / 2 + index * sweep;
    final wedge = Path()
      ..moveTo(center.dx, center.dy)
      ..arcTo(
        Rect.fromCircle(center: center, radius: radius),
        start,
        sweep,
        false,
      )
      ..close();
    final gaps = Path();
    for (final angle in [start, start + sweep]) {
      final rotation = Matrix4.identity()
        ..translateByDouble(center.dx, center.dy, 0, 1)
        ..rotateZ(angle);
      gaps.addPath(
        Path()..addRect(Rect.fromLTWH(0, -gap / 2, radius + gap, gap)),
        Offset.zero,
        matrix4: rotation.storage,
      );
    }
    return Path.combine(PathOperation.difference, wedge, gaps);
  }

  @override
  bool shouldReclip(SplitIconShareClipper oldClipper) =>
      index != oldClipper.index || count != oldClipper.count;
}

/// The menu items of a workspace button: fixing the workspace's icon to a
/// category, or letting it follow the windows, and moving the workspace from
/// [screenId] to another screen.
List<Widget> workspaceButtonMenuChildren(
  BuildContext context,
  WidgetRef ref,
  WorkspaceId workspaceId,
  ScreenId screenId,
) {
  final l10n = context.l10n;
  final forcedCategory = ref
      .read(workspaceStateProvider(workspaceId))
      .forcedCategory;
  final notifier = ref.read(workspaceStateProvider(workspaceId).notifier);
  final selectedColor = Theme.of(context).colorScheme.primary;
  MenuItemButton item({
    required WorkspaceCategory? category,
    required Widget icon,
    required String label,
  }) => MenuItemButton(
    onPressed: () => notifier.setForcedCategory(category),
    leadingIcon: icon,
    style: MenuItemButton.styleFrom(
      foregroundColor: category == forcedCategory ? selectedColor : null,
    ),
    child: Text(label),
  );
  return [
    SubmenuButton(
      leadingIcon: const ShellIcon(MdiIcons.shapeOutline),
      menuChildren: [
        item(
          category: null,
          icon: const ShellIcon(MdiIcons.autoFix),
          label: l10n.workspaceIconAutomatic,
        ),
        for (final category in WorkspaceCategory.values)
          item(
            category: category,
            icon: CategoryIcon(category: category),
            label: category.localizedName(l10n),
          ),
      ],
      child: Text(l10n.workspaceIcon),
    ),
    _MoveToScreenMenu(workspaceId: workspaceId, screenId: screenId),
  ];
}

/// Moves [workspaceId] from [screenId] to another screen, whether a monitor
/// shows it or not. Nothing when there is no other screen.
class _MoveToScreenMenu extends ConsumerWidget {
  const _MoveToScreenMenu({required this.workspaceId, required this.screenId});

  final WorkspaceId workspaceId;
  final ScreenId screenId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final others = ref
        .watch(screenManagerProvider.select((manager) => manager.screenIds))
        .where((id) => id != screenId);
    if (others.isEmpty) return const SizedBox.shrink();
    // Read now: an item acts once the menu has closed, and this widget gone.
    final screen = ref.read(screenStateProvider(screenId).notifier);
    return SubmenuButton(
      leadingIcon: const ShellIcon(MdiIcons.monitorShare),
      menuChildren: [
        for (final target in others)
          MenuItemButton(
            onPressed: () => screen.moveWorkspaceToScreen(workspaceId, target),
            child: _ScreenName(screenId: target),
          ),
      ],
      child: Text(context.l10n.moveToScreen),
    );
  }
}

/// A screen's label, and the monitor that shows it.
class _ScreenName extends ConsumerWidget {
  const _ScreenName({required this.screenId});

  final ScreenId screenId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final label = ref.watch(screenLabelProvider(screenId)).value ?? '';
    final monitor = ref.watch(monitorForScreenProvider(screenId));
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: Text(
        monitor == null ? label : '$label · $monitor',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class CategoryIcon extends StatelessWidget {
  const CategoryIcon({required this.category, super.key});
  final WorkspaceCategory category;
  @override
  Widget build(BuildContext context) => ShellIcon(switch (category) {
    WorkspaceCategory.Game => MdiIcons.gamepad,
    WorkspaceCategory.Development => MdiIcons.codeBraces,
    WorkspaceCategory.Video => MdiIcons.movieOpen,
    WorkspaceCategory.Audio => MdiIcons.music,
    WorkspaceCategory.AudioVideo => MdiIcons.playCircleOutline,
    WorkspaceCategory.Graphics => MdiIcons.palette,
    WorkspaceCategory.Office => MdiIcons.fileDocument,
    WorkspaceCategory.Science => MdiIcons.flask,
    WorkspaceCategory.Education => MdiIcons.school,
    WorkspaceCategory.FileManager => MdiIcons.folder,
    WorkspaceCategory.InstantMessaging => MdiIcons.forum,
    WorkspaceCategory.Network => MdiIcons.web,
    WorkspaceCategory.Settings => MdiIcons.cog,
    WorkspaceCategory.System => MdiIcons.desktopClassic,
    WorkspaceCategory.Utility => MdiIcons.applicationCog,
  });
}
