import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launch_morph.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launcher_bookmark_dialog.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launcher_item_icon.dart';

/// A launcher item was launched; [origin] is where it sits on screen, when
/// known, for the opening morph.
typedef LauncherItemCallback =
    void Function(LauncherItem item, LaunchOrigin? origin);

/// The item at [index] of a grid or row was launched.
typedef AppItemLaunchCallback =
    void Function(int index, LauncherItem item, LaunchOrigin? origin);

/// Reports where the item `Enter` would launch sits on screen.
typedef LaunchOriginGetter = LaunchOrigin? Function();

/// Where a launcher's [item], with its [icon] and [label], sits on screen;
/// null while one of them is not laid out.
LaunchOrigin? launchOriginOf({
  required BuildContext item,
  required BuildContext? icon,
  required BuildContext? label,
}) {
  Rect? rectOf(BuildContext? of) {
    if (of == null || !of.mounted) {
      return null;
    }
    final box = of.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) {
      return null;
    }
    return box.localToGlobal(Offset.zero) & box.size;
  }

  final itemRect = rectOf(item);
  final iconRect = rectOf(icon);
  final labelRect = rectOf(label);
  if (itemRect == null || iconRect == null || labelRect == null) {
    return null;
  }
  return (item: itemRect, icon: iconRect, label: labelRect, section: null);
}

/// An entry just launched with a morph, which detached from the launcher:
/// the launcher's own [AppEntry] of `id` fades back in at its place. `token`
/// tells one launch from the next of the same entry.
typedef AppEntryReappearance = ({String id, Object token});

/// When, in the launch morph, the launcher's entry fades back in: once the
/// detached item has left its place.
const Curve _reappear = Interval(0.35, 1, curve: Curves.easeOut);

const _maxTileExtent = 120.0;
const _tileAspectRatio = 0.8;
const _tileSpacing = 16.0;

/// The number of columns of an [AppGridSliver] whose content is [width]
/// wide: as many tiles of at most [_maxTileExtent] as fit, at least one.
int appGridColumnCount(double width) => math.max(
  1,
  ((width + _tileSpacing) / (_maxTileExtent + _tileSpacing)).ceil(),
);

/// The size of one tile in a grid of [columnCount] columns whose content is
/// [width] wide.
Size appGridTileSize(double width, int columnCount) {
  final tileWidth =
      (math.max(0, width) - (columnCount - 1) * _tileSpacing) / columnCount;
  return Size(tileWidth, tileWidth / _tileAspectRatio);
}

/// Where each entry of consecutive sections of [sectionLengths] entries
/// (flattened, in order) sits in rows of [columnCount] columns: its section,
/// its row counted across every section, and its column. Each section starts
/// a new row.
List<({int section, int row, int column})> appGridCells(
  List<int> sectionLengths,
  int columnCount,
) {
  final cells = <({int section, int row, int column})>[];
  var firstRow = 0;
  for (final (section, length) in sectionLengths.indexed) {
    for (var index = 0; index < length; index++) {
      cells.add((
        section: section,
        row: firstRow + index ~/ columnCount,
        column: index % columnCount,
      ));
    }
    firstRow += (length / columnCount).ceil();
  }
  return cells;
}

/// The flattened index reached from [index] by moving [rows] rows up
/// (negative) or down, keeping the column where the target row is long enough
/// and taking its last entry otherwise; `null` past the first or last row.
int? appGridMoveVertically(
  List<({int section, int row, int column})> cells,
  int index,
  int rows,
) {
  final (section: _, :row, :column) = cells[index];
  final targetRow = row + rows;
  int? target;
  for (final (candidate, cell) in cells.indexed) {
    if (cell.row == targetRow && cell.column <= column) {
      target = candidate;
    }
  }
  return target;
}

/// The launcher's grid, as a sliver, with the keyboard selection highlighted;
/// it ends with the cell adding a bookmark when [onAdd] is given.
///
/// A sliver so the grid scrolls with the rest of the launcher tile: browsing
/// gets the whole tile, and the grid still builds only the visible tiles.
class AppGridSliver extends StatelessWidget {
  /// Const constructor
  const AppGridSliver({
    required this.items,
    required this.columnCount,
    required this.selectedIndex,
    required this.onLaunch,
    this.onAdd,
    this.onMenuClosed,
    this.padding = 24,
    this.launchTargetIndex,
    this.launchTarget,
    this.reappearing,
    super.key,
  });

  final List<LauncherItem> items;

  final int columnCount;

  /// The highlighted item, scrolled into view; `null` highlights nothing. The
  /// one past the last is the cell adding a bookmark.
  final int? selectedIndex;

  final AppItemLaunchCallback onLaunch;

  /// Adds a bookmark.
  final VoidCallback? onAdd;

  /// See [AppEntry.onMenuClosed].
  final VoidCallback? onMenuClosed;

  /// The entry `Enter` launches (highlighted or not), which records how to
  /// find where it sits in [launchTarget].
  final int? launchTargetIndex;

  final ObjectRef<LaunchOriginGetter?>? launchTarget;

  /// The entry fading back in after its launch, if it left this section.
  final AppEntryReappearance? reappearing;

  final double padding;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: EdgeInsets.all(padding),
      sliver: SliverGrid.builder(
        itemCount: items.length + (onAdd == null ? 0 : 1),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columnCount,
          childAspectRatio: _tileAspectRatio,
          crossAxisSpacing: _tileSpacing,
          mainAxisSpacing: _tileSpacing,
        ),
        itemBuilder: (context, index) {
          if (index == items.length) {
            return _AddCell(isSelected: index == selectedIndex, onTap: onAdd!);
          }
          final item = items[index];
          return AppEntry(
            key: ValueKey(item.id),
            item: item,
            isSelected: index == selectedIndex,
            launchTarget: index == launchTargetIndex ? launchTarget : null,
            reappearing: _reappearingToken(reappearing, item),
            onLaunch: (item, origin) => onLaunch(index, item, origin),
            onMenuClosed: onMenuClosed,
          );
        },
      ),
    );
  }
}

/// One row of application tiles, sized like those of an [AppGridSliver] of
/// [columnCount] columns, so the two line up when stacked.
class AppRow extends StatelessWidget {
  const AppRow({
    required this.items,
    required this.columnCount,
    required this.selectedIndex,
    required this.onLaunch,
    this.onMenuClosed,
    this.padding = 24,
    this.launchTargetIndex,
    this.launchTarget,
    this.reappearing,
    super.key,
  });

  /// The items; past [columnCount] they are left out.
  final List<LauncherItem> items;

  final int columnCount;

  /// The highlighted entry; `null` highlights nothing.
  final int? selectedIndex;

  final AppItemLaunchCallback onLaunch;

  /// See [AppEntry.onMenuClosed].
  final VoidCallback? onMenuClosed;

  /// See [AppGridSliver.launchTargetIndex].
  final int? launchTargetIndex;

  final ObjectRef<LaunchOriginGetter?>? launchTarget;

  /// The entry fading back in after its launch, if it left this section.
  final AppEntryReappearance? reappearing;

  final double padding;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tile = appGridTileSize(
          constraints.maxWidth - 2 * padding,
          columnCount,
        );
        return Padding(
          padding: EdgeInsets.all(padding),
          child: Row(
            spacing: _tileSpacing,
            children: [
              for (final (index, item) in items.take(columnCount).indexed)
                SizedBox.fromSize(
                  size: tile,
                  child: AppEntry(
                    key: ValueKey(item.id),
                    item: item,
                    isSelected: index == selectedIndex,
                    launchTarget: index == launchTargetIndex
                        ? launchTarget
                        : null,
                    reappearing: _reappearingToken(reappearing, item),
                    onLaunch: (item, origin) => onLaunch(index, item, origin),
                    onMenuClosed: onMenuClosed,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

Object? _reappearingToken(
  AppEntryReappearance? reappearing,
  LauncherItem item,
) =>
    reappearing != null && reappearing.id == item.id ? reappearing.token : null;

/// An item of the launcher's grid; a bookmark has a menu (right click or long
/// press) renaming and removing it.
class AppEntry extends HookConsumerWidget {
  /// Const constructor
  const AppEntry({
    required this.item,
    required this.onLaunch,
    this.isSelected = false,
    this.launchTarget,
    this.reappearing,
    this.onMenuClosed,
    super.key,
  });

  final LauncherItem item;

  /// Whether the keyboard selection is on this entry (`Enter` launches it).
  final bool isSelected;

  final LauncherItemCallback onLaunch;

  /// Its menu, or the dialog it opened, gives the keyboard back.
  final VoidCallback? onMenuClosed;

  /// Set when `Enter` would launch this entry: it records there how to find
  /// where it sits, so the launch can start the opening morph from it.
  final ObjectRef<LaunchOriginGetter?>? launchTarget;

  /// Set (a new value per launch) when this entry was just launched with a
  /// morph: the launched item has detached from it, so it starts hidden and
  /// a new one fades in at its place along the morph.
  final Object? reappearing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final menu = useMemoized(MenuController.new);
    // Takes the keyboard from the search as the menu opens: the arrows walk
    // the menu, and Escape closes it.
    final menuFocus = useFocusNode(debugLabel: 'launcher item menu');
    final iconKey = useMemoized(GlobalKey.new);
    final labelKey = useMemoized(GlobalKey.new);
    final reappearance = useAnimationController(
      duration: launchMorphDuration,
      initialValue: 1,
    );
    final opacity = useMemoized(
      () => reappearance.drive(CurveTween(curve: _reappear)),
      [reappearance],
    );
    useEffect(() {
      if (reappearing != null) {
        reappearance.forward(from: 0);
      }
      return null;
    }, [reappearing]);

    LaunchOrigin? origin() => launchOriginOf(
      item: context,
      icon: iconKey.currentContext,
      label: labelKey.currentContext,
    );

    launchTarget?.value = origin;

    _useScrollIntoView(context, isSelected: isSelected);

    final item = this.item;
    final cell = _Cell(
      isSelected: isSelected,
      onTap: () => onLaunch(item, origin()),
      onMenu: item is LauncherBookmark
          ? (position) => menu.open(position: position)
          : null,
      icon: AspectRatio(
        key: iconKey,
        aspectRatio: 1,
        child: LauncherItemIcon(item: item),
      ),
      label: Text(
        key: labelKey,
        item.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
      ),
    );

    Future<void> rename(LauncherBookmark bookmark) async {
      await showDialog<void>(
        context: context,
        builder: (_) => LauncherBookmarkDialog(bookmark: bookmark),
      );
      onMenuClosed?.call();
    }

    return FadeTransition(
      opacity: opacity,
      child: item is! LauncherBookmark
          ? cell
          : MenuAnchor(
              controller: menu,
              consumeOutsideTap: true,
              onOpen: () => WidgetsBinding.instance.addPostFrameCallback((_) {
                if (menuFocus.context != null) {
                  menuFocus.requestFocus();
                }
              }),
              onClose: onMenuClosed,
              menuChildren: [
                MenuItemButton(
                  focusNode: menuFocus,
                  leadingIcon: const ShellIcon(MdiIcons.pencil),
                  onPressed: () => unawaited(rename(item)),
                  child: Text(context.l10n.rename),
                ),
                MenuItemButton(
                  leadingIcon: const ShellIcon(MdiIcons.bookmarkRemove),
                  onPressed: () => unawaited(removeLauncherBookmark(ref, item)),
                  child: Text(context.l10n.browserRemoveBookmark),
                ),
              ],
              // Where it leads: its name may not say it.
              child: Tooltip(
                message: item.address,
                waitDuration: const Duration(milliseconds: 600),
                child: cell,
              ),
            ),
    );
  }
}

/// The cell adding a bookmark, at the end of the grid.
class _AddCell extends HookWidget {
  const _AddCell({required this.isSelected, required this.onTap});

  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    _useScrollIntoView(context, isSelected: isSelected);
    final colorScheme = Theme.of(context).colorScheme;
    return _Cell(
      isSelected: isSelected,
      onTap: onTap,
      icon: AspectRatio(
        aspectRatio: 1,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest.shortestSide;
            return DecoratedBox(
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(size * 0.22),
              ),
              child: Center(
                child: ShellIcon(
                  MdiIcons.bookmarkPlus,
                  size: size * 0.45,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            );
          },
        ),
      ),
      label: Text(
        context.l10n.add,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(color: colorScheme.onSurfaceVariant),
      ),
    );
  }
}

/// A cell of the grid: an [icon] over a [label], outlined while selected.
class _Cell extends StatelessWidget {
  const _Cell({
    required this.isSelected,
    required this.onTap,
    required this.icon,
    required this.label,
    this.onMenu,
  });

  final bool isSelected;
  final VoidCallback onTap;

  /// Opens its menu at a position in it.
  final ValueChanged<Offset>? onMenu;
  final Widget icon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final borderRadius = BorderRadius.circular(24);
    final onMenu = this.onMenu;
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
        onSecondaryTapUp: onMenu == null
            ? null
            : (details) => onMenu(details.localPosition),
        onLongPress: onMenu == null
            ? null
            : () => onMenu(
                (context.findRenderObject()! as RenderBox).size.center(
                  Offset.zero,
                ),
              ),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            children: [
              // Gives way to the label in the narrowest cells.
              Flexible(
                child: Padding(padding: const EdgeInsets.all(10), child: icon),
              ),
              label,
            ],
          ),
        ),
      ),
    );
  }
}

/// The keyboard selection scrolls into view, by the least scroll that reveals
/// it, through every enclosing scrollable.
void _useScrollIntoView(BuildContext context, {required bool isSelected}) =>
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
