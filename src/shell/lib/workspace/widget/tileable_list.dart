import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/notification/provider/notification_channel.dart';
import 'package:shell/notification/widget/notification_area.dart';
import 'package:shell/shared/widget/cross_reorderable_list.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/current_workspace_id.dart';
import 'package:shell/workspace/widget/tab_squeeze.dart';
import 'package:shell/workspace/widget/tileable/persistent_window/persistent_window.dart';
import 'package:shell/workspace/widget/tileable/tileable.dart';

/// The durable identity of a panel item: a window keeps its key across
/// reorders, and the launcher slot is a singleton.
Object _panelKey(Tileable tileable) => tileable is PersistentWindowTileable
    ? tileable.windowId
    : const ValueKey('application-launcher');

class TileableListView extends StatelessWidget {
  const TileableListView({
    required this.tileableList,
    this.endPadding = 0,
    super.key,
  });
  final List<Tileable> tileableList;

  /// The room held after the last tile, so the list scrolls as soon as a
  /// tile would pass under what floats over its end.
  final double endPadding;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _TileableTabs(
      tileableList: tileableList,
      endPadding: endPadding,
      width: constraints.maxWidth,
    ),
  );
}

class _TileableTabs extends HookConsumerWidget {
  const _TileableTabs({
    required this.tileableList,
    required this.endPadding,
    required this.width,
  });

  final List<Tileable> tileableList;
  final double endPadding;

  /// The width the tabs are shown in, [endPadding] included.
  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final workspaceId = CurrentWorkspaceId.of(context);
    final workspaceState = ref.watch(workspaceStateProvider(workspaceId));
    final animationController = useAnimationController(
      duration: const Duration(milliseconds: 200),
      upperBound: workspaceState.tileableWindowList.length.toDouble(),
      initialValue: workspaceState.selectedIndex.toDouble(),
      keys: [tileableList.length],
    );
    final dropInProgressState = useState(false);

    // The keys must outlive a rebuild: `tileableList` is rebuilt from fresh
    // `Tileable` instances whenever the workspace changes, and a new key on the
    // item's `LayoutBuilder` would remount its subtree. That drops the
    // pointer's ink ripple (and any transient state) halfway through a click,
    // exactly when selecting a tileable moves the indicator.
    final tileableKeys = useMemoized(() => <Object, GlobalKey>{});
    final liveKeys = {for (final tileable in tileableList) _panelKey(tileable)};
    tileableKeys.removeWhere((key, _) => !liveKeys.contains(key));
    final tileableKeyList = [
      for (final tileable in tileableList)
        tileableKeys.putIfAbsent(_panelKey(tileable), GlobalKey.new),
    ];

    final offsetMap = useState(IMap<GlobalKey, Offset>());
    useEffect(() {
      animationController.animateTo(
        workspaceState.selectedIndex.toDouble(),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
      );
      return null;
    }, [workspaceState.selectedIndex]);

    final listKey = useMemoized(GlobalKey.new);

    // The tabs squeeze to fit before the list scrolls, and the list follows
    // the selection: scrolling over it selects tiles.
    final scrollController = useScrollController();
    final vsync = useSingleTickerProvider();
    final layout = useMemoized(
      () => TabRowLayout(vsync: vsync, scrollController: scrollController),
    );
    useEffect(() => layout.dispose, [layout]);
    layout.configure(
      keys: [for (final tileable in tileableList) _panelKey(tileable)],
      selectedIndex: workspaceState.selectedIndex,
      width: width,
      endPadding: endPadding,
    );

    Widget buildItem(BuildContext context, Tileable tileable) {
      final index = tileableList.indexOf(tileable);
      return HookBuilder(
        builder: (context) {
          final menuController = useMemoized(MenuController.new);
          final panelWidget = tileable.buildPanelWidget(context, ref);
          final tileableWidget = tileable is PersistentWindowTileable
              ? NotificationArea(
                  channel: windowNotificationChannel(tileable.windowId),
                  anchor: NotificationAnchor.below,
                  child: panelWidget,
                )
              : panelWidget;
          final tileableMenuChildren = tileable.buildMenuChildren(context, ref);
          return SqueezableTab(
            layout: layout,
            tabKey: _panelKey(tileable),
            child: SizedBox(
              height: double.infinity,
              child: InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                onTap: index < 0
                    ? null
                    : () => ref
                          .read(workspaceStateProvider(workspaceId).notifier)
                          .setSelectedIndex(index),
                onLongPress: menuController.open,
                onSecondaryTap: menuController.open,
                child: MenuAnchor(
                  controller: menuController,
                  // The workspace hosts a local Overlay for notification popups;
                  // keep the tile context menu on the root overlay so it is not
                  // clipped by the workspace.
                  useRootOverlay: true,
                  menuChildren: tileableMenuChildren,
                  child: tileableWidget,
                ),
              ),
            ),
          );
        },
      );
    }

    return CustomPaint(
      painter: TileableIndicatorPainter(
        controller: animationController,
        scrollController: scrollController,
        layoutAnimation: layout.animation,
        index: workspaceState.selectedIndex,
        tileableKeyList: tileableKeyList,
        listKey: listKey,
        length: tileableList.length,
        offsetMap: offsetMap.value,
        indicator: const TileableIndicator(
          border: Border(bottom: BorderSide(width: 2, color: Colors.white)),
        ),
        disabled: dropInProgressState.value,
      ),
      child: CrossReorderableList<Tileable>(
        key: listKey,
        scrollDirection: Axis.horizontal,
        controller: scrollController,
        physics: const NeverScrollableScrollPhysics(),
        // Every tab is built, so any of them can be revealed.
        scrollCacheExtent: const ScrollCacheExtent.pixels(10000),
        padding: EdgeInsetsDirectional.only(end: endPadding),
        itemKey: (tileable) => tileable is PersistentWindowTileable
            ? ValueKey(tileable.windowId)
            : const ValueKey('application-launcher'),
        onDropInProgress: (dropInProgress) =>
            dropInProgressState.value = dropInProgress,
        itemBuilder: (context, tileable) {
          // if dropInProgress the tileable could not be in the list
          // so we don't try to record it offset and display a normal item
          final index = tileableList.indexOf(tileable);
          // Accepted transfers update the workspace asynchronously. Keep an
          // incoming preview safe until the authoritative list contains it.
          if (dropInProgressState.value || index < 0) {
            return buildItem(context, tileable);
          }
          return LayoutBuilder(
            key: tileableKeyList[index],
            builder: (context, constraints) {
              // call with delay to prevent FlutterError (setState() or markNeedsBuild() called during build.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final listBox = listKey.currentContext?.findRenderObject();
                final renderBox = tileableKeyList[index].currentContext
                    ?.findRenderObject();
                if (listBox is! RenderBox || renderBox is! RenderBox) {
                  return;
                }
                // Relative to the list, not the screen: the workspace slides
                // the whole panel when it changes, and this is only measured
                // when the tab is laid out, so a screen position taken during
                // a slide would leave the indicator off the panel for good.
                final offset = renderBox.localToGlobal(
                  Offset.zero,
                  ancestor: listBox,
                );
                if (offset != offsetMap.value[tileableKeyList[index]]) {
                  offsetMap.value = offsetMap.value.add(
                    tileableKeyList[index],
                    offset,
                  );
                }
              });
              return buildItem(context, tileable);
            },
          );
        },
        feedbackBuilder: (context, tileable) => Material(
          color: Colors.transparent,
          child: buildItem(context, tileable),
        ),
        dataList: tileableList.toList(),
        onListChanged: (updatedTileableList) {
          if (updatedTileableList.length > tileableList.length) {
            final addedTileableList = updatedTileableList
                .whereType<PersistentWindowTileable>()
                .where(
                  (element) => !workspaceState.tileableWindowList.contains(
                    element.windowId,
                  ),
                )
                .toList();
            for (final tileable in addedTileableList) {
              ref
                  .read(workspaceStateProvider(workspaceId).notifier)
                  .insertWindow(
                    tileable.windowId,
                    updatedTileableList.indexOf(tileable),
                  );
            }
          } else if (updatedTileableList.length < tileableList.length) {
            // The destination's insertWindow/addWindow owns the transfer,
            // including removal from this workspace. A second asynchronous
            // removal here races that transfer and can erase its new owner.
            return;
          } else {
            ref
                .read(workspaceStateProvider(workspaceId).notifier)
                .reorderWindowList(
                  updatedTileableList
                      .whereType<PersistentWindowTileable>()
                      .map((e) => e.windowId)
                      .toIList(),
                );
          }
        },
      ),
    );
  }
}

/// A decoration painted behind the selected tab
class TileableIndicator extends Decoration {
  ///
  const TileableIndicator({
    this.backgroundColor = const Color.fromRGBO(255, 255, 255, 0.1),
    this.border = const Border(),
  });
  final Color backgroundColor;

  /// The color and weight of the line drawn below the selected tab.
  final Border border;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) {
    return _TileableIndicatorPainter(this, onChanged);
  }

  Rect _indicatorRectFor(Rect rect) {
    final indicator = rect;
    return indicator;
  }

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) {
    return Path()..addRect(_indicatorRectFor(rect));
  }
}

class _TileableIndicatorPainter extends BoxPainter {
  _TileableIndicatorPainter(this.decoration, super.onChanged);

  final TileableIndicator decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    assert(configuration.size != null, 'No size');
    final rect = offset & configuration.size!;
    if (rect.hasNaN) return;

    final backgroundPaint = Paint()..color = decoration.backgroundColor;
    canvas.drawRect(rect, backgroundPaint);
    decoration.border.paint(canvas, rect);
  }
}

/// This CustomPainter is inspired from the TabBarIndicator
/// We keep track of the tabs offset and size to draw the indicator
class TileableIndicatorPainter extends CustomPainter {
  ///
  TileableIndicatorPainter({
    required this.index,
    required this.length,
    required this.controller,
    required this.scrollController,
    required this.layoutAnimation,
    required this.indicator,
    required this.tileableKeyList,
    required this.listKey,
    required this.offsetMap,
    this.disabled = false,
  }) : super(
         repaint: Listenable.merge([
           controller,
           scrollController,
           layoutAnimation,
         ]),
       );

  /// The index of the tab that is currently selected.
  final int index;

  /// The total number of tabs.
  final int length;

  /// The animation controller animating the selected tab indicator.
  final AnimationController controller;

  /// The scroll of the list, which moves the indicator with its tab.
  final ScrollController scrollController;

  /// Ticks while the tabs change widths.
  final Listenable layoutAnimation;

  /// The decoration of the selected tab indicator.
  final Decoration indicator;

  /// Whether the indicator is disabled.
  final bool disabled;

  /// The list of keys for the tabs.
  final List<GlobalKey> tileableKeyList;

  /// The key of the list containing the tabs.
  final GlobalKey listKey;

  /// The offset of the tabs, relative to the list.
  final IMap<GlobalKey, Offset> offsetMap;

  Rect? _currentRect;
  BoxPainter? _painter;
  bool _needsPaint = false;
  void markNeedsPaint() {
    _needsPaint = true;
  }

  void dispose() {
    _painter?.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (disabled) return;
    _needsPaint = false;
    _painter ??= indicator.createBoxPainter(markNeedsPaint);
    final listBox = listKey.currentContext!.findRenderObject()! as RenderBox;
    final value = controller.view.value;
    final ltr = index > value;

    final from = (ltr ? value.floor() : value.ceil()).clamp(
      0,
      length,
    ); // ignore_clamp_double_lint
    final to = (ltr ? from + 1 : from - 1).clamp(
      0,
      length,
    ); // ignore_clamp_double_lint

    // from
    final fromKey = tileableKeyList[from];
    RenderBox? fromBox;
    try {
      fromBox = fromKey.currentContext?.findRenderObject() as RenderBox?;
    } catch (e) {
      fromBox = null;
    }
    final fromRelativeOffset =
        fromBox?.localToGlobal(Offset.zero, ancestor: listBox) ??
        offsetMap.get(fromKey) ??
        Offset.zero;
    final fromRect = Rect.fromLTWH(
      fromRelativeOffset.dx,
      fromRelativeOffset.dy,
      fromBox?.size.width ?? 0,
      fromBox?.size.height ?? size.height,
    );

    // to
    final toKey = tileableKeyList[to];
    RenderBox? toBox;
    try {
      toBox = toKey.currentContext?.findRenderObject() as RenderBox?;
    } catch (e) {
      toBox = null;
    }
    final toRelativeOffset =
        toBox?.localToGlobal(Offset.zero, ancestor: listBox) ??
        offsetMap.get(toKey) ??
        Offset.zero;
    final toRect = Rect.fromLTWH(
      toRelativeOffset.dx,
      toRelativeOffset.dy,
      toBox?.size.width ?? 0,
      toBox?.size.height ?? size.height,
    );

    _currentRect = Rect.lerp(fromRect, toRect, (value - from).abs());
    assert(_currentRect != null);

    final configuration = ImageConfiguration(size: _currentRect!.size);

    canvas.clipRect(Offset.zero & size);
    _painter!.paint(canvas, _currentRect!.topLeft, configuration);
  }

  @override
  bool shouldRepaint(TileableIndicatorPainter oldDelegate) {
    return _needsPaint ||
        controller != oldDelegate.controller ||
        index != oldDelegate.index ||
        indicator != oldDelegate.indicator ||
        length != oldDelegate.length ||
        disabled != oldDelegate.disabled ||
        offsetMap != oldDelegate.offsetMap;
  }
}
