import 'dart:math' as math;
import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// The narrowest a tab is squeezed.
const minSqueezedTabWidth = 180.0;

/// The widths of a tab: the one it has on its own ([natural]), and the least
/// its content fits in ([minimum], the buttons of a selected page).
typedef TabWidths = ({double natural, double minimum});

/// The width [tabs] are limited to so that they fit in [available].
///
/// The widest tabs give up their room first, down to [minSqueezedTabWidth];
/// infinite when they all fit at their own width. A tab whose minimum is
/// wider than the limit keeps its minimum, and the others make up for it.
double squeezedTabWidth(Iterable<TabWidths> tabs, double available) {
  var limit = double.infinity;
  var room = available;
  var squeezed = tabs.toList();
  while (squeezed.isNotEmpty) {
    limit = math.min(
      limit,
      _sharedWidth([for (final tab in squeezed) tab.natural], room),
    );
    final shared = <TabWidths>[];
    for (final tab in squeezed) {
      if (tab.minimum > limit) {
        room -= tab.minimum;
      } else {
        shared.add(tab);
      }
    }
    if (shared.length == squeezed.length) break;
    squeezed = shared;
  }
  return limit;
}

double _sharedWidth(List<double> widths, double available) {
  final sorted = widths..sort();
  var room = available;
  for (final (index, width) in sorted.indexed) {
    final share = room / (sorted.length - index);
    if (width > share) {
      // Whole pixels: a rounding error would leave the list scrollable.
      return math.max(share.floorToDouble(), minSqueezedTabWidth);
    }
    room -= width;
  }
  return double.infinity;
}

/// The width of a tab limited to [limit].
double _limitedWidth(TabWidths tab, double limit) =>
    math.min(tab.natural, math.max(tab.minimum, limit));

/// The widths of a row of tabs, and the scroll that keeps the selected one in
/// view.
///
/// Both move together: a new tab grows out of nothing while the others give
/// it their room, so a row that fits before and after a change never
/// overflows in between.
class TabRowLayout {
  TabRowLayout({required TickerProvider vsync, required this.scrollController})
    : _controller = AnimationController(
        vsync: vsync,
        duration: const Duration(milliseconds: 200),
        value: 1,
      ) {
    _controller
      ..addListener(_scroll)
      ..addStatusListener((status) {
        if (status.isCompleted) _settleScroll();
      });
  }

  final ScrollController scrollController;
  final AnimationController _controller;

  /// Ticks while the widths change.
  Listenable get animation => _controller;

  /// The widths each tab asks for.
  final _tabWidths = <Object, TabWidths>{};

  /// The widths of the tabs dragged over the row without being part of it:
  /// one dropped here starts from its width.
  final _visitorWidths = <Object, double>{};

  Map<Object, double> _from = const {};
  Map<Object, double> _to = const {};
  double _maxWidth = double.infinity;

  bool _hovered = false;

  /// The limit the tabs keep since one was closed under the pointer.
  double? _heldMaxWidth;
  double? _scrollFrom;
  double? _scrollTo;

  List<Object> _keys = const [];
  int _selectedIndex = 0;
  double _width = 0;

  /// The row width the tabs were last laid out for; null before the first.
  double? _laidOutWidth;
  bool _updateScheduled = false;
  bool _disposed = false;

  double get _progress => Curves.easeInOut.transform(_controller.value);

  /// Describes the row: its tabs in order, the selected one, and its [width].
  void configure({
    required List<Object> keys,
    required int selectedIndex,
    required double width,
  }) {
    if (listEquals(keys, _keys) &&
        selectedIndex == _selectedIndex &&
        width == _width) {
      return;
    }
    _keys = keys;
    _selectedIndex = selectedIndex;
    _width = width;
    _scheduleUpdate();
  }

  /// Sets whether the pointer is over the row. The tabs do not take the room of
  /// those closed meanwhile, so that the next one comes under the pointer.
  void setHovered({required bool value}) {
    if (value == _hovered) return;
    _hovered = value;
    if (value || _heldMaxWidth == null) return;
    _heldMaxWidth = null;
    _scheduleUpdate();
  }

  void dispose() {
    _disposed = true;
    _controller.dispose();
  }

  void _measured(Object key, TabWidths widths) {
    if (_tabWidths[key] == widths) return;
    _tabWidths[key] = widths;
    if (_keys.contains(key)) _scheduleUpdate();
  }

  /// The width tab [key] is shown at, and the one it is going to.
  ({double width, double target}) _widthsOf(Object key, TabWidths widths) {
    final target = _to[key];
    if (target != null) {
      final from = _from[key] ?? target;
      return (width: lerpDouble(from, target, _progress)!, target: target);
    }
    final limited = _limitedWidth(widths, _maxWidth);
    if (_keys.contains(key) && _laidOutWidth != null) {
      // Just added: the room is made from the next frame on.
      return (width: _visitorWidths[key] ?? 0, target: limited);
    }
    if (!_keys.contains(key)) _visitorWidths[key] = limited;
    return (width: limited, target: limited);
  }

  void _scheduleUpdate() {
    if (_updateScheduled) return;
    _updateScheduled = true;
    // At the start of the next frame: by then every tab is measured, and
    // nothing is left to lay out again between frames.
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      _updateScheduled = false;
      if (!_disposed) _update();
    });
  }

  void _update() {
    final keys = _keys;
    // A tab not laid out yet reports its width, which updates again.
    if (!scrollController.hasClients || !keys.every(_tabWidths.containsKey)) {
      return;
    }
    if (_laidOutWidth != _width || !keys.every(_to.containsKey)) {
      _heldMaxWidth = null;
    } else if (_hovered && _to.length > keys.length) {
      _heldMaxWidth ??= _maxWidth;
    }
    final maxWidth = math.min(
      _heldMaxWidth ?? double.infinity,
      squeezedTabWidth([for (final key in keys) _tabWidths[key]!], _width),
    );
    final from = {
      for (final key in keys) key: _widthsOf(key, _tabWidths[key]!).width,
    };
    final to = {
      for (final key in keys) key: _limitedWidth(_tabWidths[key]!, maxWidth),
    };
    final position = scrollController.position;
    final scrollTo = _revealingScroll(position.pixels, to);
    final resized = _laidOutWidth != _width;
    _laidOutWidth = _width;
    _maxWidth = maxWidth;
    _tabWidths.removeWhere((key, _) => !keys.contains(key));
    keys.forEach(_visitorWidths.remove);
    if (!resized && mapEquals(to, _to) && scrollTo == _scrollTo) return;

    _from = from;
    _to = to;
    _scrollFrom = position.pixels;
    _scrollTo = scrollTo;
    if (resized) {
      // Follow the row's own size at once, as the rest of the panel does.
      _from = to;
      _controller.value = 0;
      _controller.value = 1;
      return;
    }
    _controller.forward(from: 0);
  }

  /// The scroll nearest to [pixels] showing the whole selected tab, once the
  /// tabs have [widths].
  double _revealingScroll(double pixels, Map<Object, double> widths) {
    var start = 0.0;
    var total = 0.0;
    for (final (index, key) in _keys.indexed) {
      if (index < _selectedIndex) start += widths[key]!;
      total += widths[key]!;
    }
    final selected = _keys.elementAtOrNull(_selectedIndex);
    final end = start + (widths[selected] ?? 0) - _width;
    // A tab wider than the room left shows its start.
    final revealing = end > start ? start : clampDouble(pixels, end, start);
    return clampDouble(revealing, 0, math.max(0, total - _width));
  }

  void _scroll() {
    final from = _scrollFrom;
    final to = _scrollTo;
    if (from == null || to == null || !scrollController.hasClients) return;
    final position = scrollController.position;
    if (!position.hasContentDimensions) return;
    final pixels = clampDouble(
      lerpDouble(from, to, _progress)!,
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (pixels != position.pixels) position.jumpTo(pixels);
  }

  /// The last tick runs before its frame's layout makes the room to scroll to.
  void _settleScroll() {
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      if (!_disposed && _controller.isCompleted) _scroll();
    });
  }
}

/// A tab of a [TabRowLayout], identified by [tabKey].
class SqueezableTab extends SingleChildRenderObjectWidget {
  const SqueezableTab({
    required this.layout,
    required this.tabKey,
    required super.child,
    super.key,
  });

  final TabRowLayout layout;
  final Object tabKey;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSqueezableTab(layout, tabKey);

  @override
  void updateRenderObject(
    BuildContext context,
    // The render object is this widget's own.
    // ignore: library_private_types_in_public_api
    _RenderSqueezableTab renderObject,
  ) => renderObject.update(layout, tabKey);
}

class _RenderSqueezableTab extends RenderProxyBox {
  _RenderSqueezableTab(this._layout, this._tabKey);

  TabRowLayout _layout;
  Object _tabKey;
  final _clip = LayerHandle<ClipRectLayer>();

  void update(TabRowLayout layout, Object tabKey) {
    // Rebuilt with the row: whether the tab is part of it may have changed.
    markNeedsLayout();
    _tabKey = tabKey;
    if (identical(layout, _layout)) return;
    if (attached) _layout.animation.removeListener(markNeedsLayout);
    _layout = layout;
    if (attached) _layout.animation.addListener(markNeedsLayout);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _layout.animation.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _layout.animation.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }

  @override
  void performLayout() {
    final child = this.child!;
    final widths = (
      natural: child.getMaxIntrinsicWidth(constraints.maxHeight),
      minimum: child.getMinIntrinsicWidth(constraints.maxHeight),
    );
    _layout._measured(_tabKey, widths);
    final (:width, :target) = _layout._widthsOf(_tabKey, widths);
    // A tab growing out of nothing is uncovered rather than squeezed to
    // nothing, which its content does not fit in.
    final childWidth = math.max(width, math.min(target, minSqueezedTabWidth));
    child.layout(constraints.tighten(width: childWidth), parentUsesSize: true);
    size = constraints.constrain(Size(width, child.size.height));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final child = this.child!;
    final naturalWidth = child.getMaxIntrinsicWidth(constraints.maxHeight);
    final height = child
        .getDryLayout(constraints.tighten(width: naturalWidth))
        .height;
    return constraints.constrain(Size(naturalWidth, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child!.size.width <= size.width) {
      _clip.layer = null;
      super.paint(context, offset);
      return;
    }
    _clip.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      super.paint,
      oldLayer: _clip.layer,
    );
  }
}
