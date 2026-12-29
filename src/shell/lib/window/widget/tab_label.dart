import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// What a tab shows between its icon and its actions: its [title], or the
/// [controls] an application shows instead.
///
/// With a [width] (the controls'), both ask for it, so that going from one to
/// the other does not resize the tab; without, the title asks for its own. A
/// title may be squeezed to nothing; controls keep their width.
class TabLabel extends StatelessWidget {
  const TabLabel({required this.title, this.controls, this.width, super.key});

  final Widget title;
  final Widget? controls;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final controls = this.controls;
    return _TabLabelWidth(
      width: width,
      isSqueezable: controls == null,
      child: controls == null
          ? title
          // A squeezed tab uncovers them as it grows.
          : ClipRect(
              child: OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                minWidth: 0,
                maxWidth: double.infinity,
                child: controls,
              ),
            ),
    );
  }
}

class _TabLabelWidth extends SingleChildRenderObjectWidget {
  const _TabLabelWidth({
    required this.width,
    required this.isSqueezable,
    required super.child,
  });

  final double? width;
  final bool isSqueezable;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTabLabelWidth(width, isSqueezable: isSqueezable);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTabLabelWidth renderObject,
  ) => renderObject.update(width, isSqueezable: isSqueezable);
}

class _RenderTabLabelWidth extends RenderProxyBox {
  _RenderTabLabelWidth(this._width, {required bool isSqueezable})
    : _isSqueezable = isSqueezable;

  double? _width;
  bool _isSqueezable;

  void update(double? width, {required bool isSqueezable}) {
    if (width == _width && isSqueezable == _isSqueezable) return;
    _width = width;
    _isSqueezable = isSqueezable;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _isSqueezable ? 0 : computeMaxIntrinsicWidth(height);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _width ?? super.computeMaxIntrinsicWidth(height);
}
