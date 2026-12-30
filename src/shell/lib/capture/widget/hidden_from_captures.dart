import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/capture/provider/private_windows.dart';
import 'package:shell/capture/util/private_marks.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// Shows [child] to the user only, while [hidden]: screenshots, recordings and
/// screen sharing have a plain surface with the private mark in its place, and
/// over it, whatever is drawn there.
class HiddenFromCaptures extends SingleChildRenderObjectWidget {
  const HiddenFromCaptures({
    required this.hidden,
    required super.child,
    this.isLine = false,
    super.key,
  });

  final bool hidden;

  /// A tab or a card, marked in one line; else a tile.
  final bool isLine;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHiddenFromCaptures(hidden: hidden, isLine: isLine);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderHiddenFromCaptures)
    ..hidden = hidden
    ..isLine = isLine;
}

class _RenderHiddenFromCaptures extends RenderProxyBox {
  _RenderHiddenFromCaptures({required bool hidden, required bool isLine})
    : _hidden = hidden,
      _isLine = isLine;

  bool _hidden;
  set hidden(bool value) {
    if (value == _hidden) {
      return;
    }
    _hidden = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  bool _isLine;
  set isLine(bool value) {
    if (value == _isLine) {
      return;
    }
    _isLine = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _hidden;

  /// Not there for the pointer: a child may take it outside its own bounds (a
  /// floating window's resize handles).
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      child?.hitTest(result, position: position) ?? false;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_hidden) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final mark = (layer as PrivateLayer?) ?? PrivateLayer();
    final root = owner?.rootNode;
    mark
      ..rect = offset & size
      ..isLine = _isLine
      ..view = root is RenderView ? root : null;
    layer = mark;
    context.pushLayer(mark, super.paint, offset);
  }
}

/// [HiddenFromCaptures] while tile [windowId] is private.
class PrivateTileArea extends ConsumerWidget {
  const PrivateTileArea({
    required this.windowId,
    required this.child,
    this.isLine = false,
    super.key,
  });

  final ApplicationTileId windowId;
  final Widget child;

  /// See [HiddenFromCaptures.isLine].
  final bool isLine;

  @override
  Widget build(BuildContext context, WidgetRef ref) => HiddenFromCaptures(
    hidden: ref.watch(
      applicationTileStateProvider(windowId).select((tile) => tile.private),
    ),
    isLine: isLine,
    child: child,
  );
}

/// [HiddenFromCaptures] while [metaWindowId] is a window of a private tile.
class PrivateWindowArea extends ConsumerWidget {
  const PrivateWindowArea({
    required this.metaWindowId,
    required this.child,
    this.isLine = false,
    super.key,
  });

  final MetaWindowId metaWindowId;
  final Widget child;

  /// See [HiddenFromCaptures.isLine].
  final bool isLine;

  @override
  Widget build(BuildContext context, WidgetRef ref) => HiddenFromCaptures(
    hidden: ref.watch(
      privateWindowsProvider.select(
        (windows) => windows.contains(metaWindowId),
      ),
    ),
    isLine: isLine,
    child: child,
  );
}
