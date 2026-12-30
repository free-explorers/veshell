import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// Where a frame shows a private tile: part of the view [viewId], in its
/// physical pixels.
@immutable
class PrivateMark {
  const PrivateMark({
    required this.viewId,
    required this.rect,
    required this.isLine,
  });

  final int viewId;
  final Rect rect;

  /// A tab or a card, whose mark is a line of text; else a tile.
  final bool isLine;

  @override
  bool operator ==(Object other) =>
      other is PrivateMark &&
      other.viewId == viewId &&
      other.rect == rect &&
      other.isLine == isLine;

  @override
  int get hashCode => Object.hash(viewId, rect, isLine);

  @override
  String toString() => 'PrivateMark($viewId, $rect, isLine: $isLine)';
}

typedef _ReportNative = ffi.Void Function(ffi.Pointer<ffi.Double>, ffi.Size);
typedef _Report = void Function(ffi.Pointer<ffi.Double>, int);

/// Tells the compositor where each frame shows private tiles, for captures to
/// cover them there (`src/embedder/capture/private_mask.rs`).
///
/// Read off the layers a frame is made of, once painted and before it is
/// submitted (see `VeshellBinding`): what is not painted has none, what moves
/// is where the frame has it. Called straight, as a message could come after
/// the frame.
class PrivateMarks {
  PrivateMarks._();

  static final instance = PrivateMarks._();

  /// The frames the compositor may take a report for, less one: as many are
  /// drawn once the marks no longer change, so it covers nothing in excess
  /// (`PENDING_REPORTS`).
  static const _settlingFrames = 3;

  final _layers = <PrivateLayer>{};

  /// What the compositor is told through, once known.
  void Function(List<PrivateMark> marks)? sink;

  List<PrivateMark> _last = const [];
  int _unchanged = _settlingFrames;

  /// Tells the compositor through its function at [address].
  void reportTo(int address) {
    final report = ffi.Pointer<ffi.NativeFunction<_ReportNative>>.fromAddress(
      address,
    ).asFunction<_Report>(isLeaf: true);
    var buffer = ffi.nullptr.cast<ffi.Double>();
    var capacity = 0;
    sink = (marks) {
      final length = marks.length * 6;
      if (length > capacity) {
        if (buffer != ffi.nullptr) {
          calloc.free(buffer);
        }
        capacity = length;
        buffer = calloc<ffi.Double>(capacity);
      }
      final values = length == 0 ? null : buffer.asTypedList(length);
      for (final (index, mark) in marks.indexed) {
        values!.setAll(index * 6, [
          mark.viewId.toDouble(),
          mark.rect.left,
          mark.rect.top,
          mark.rect.right,
          mark.rect.bottom,
          if (mark.isLine) 1 else 0,
        ]);
      }
      report(buffer, length);
    };
    // What shows already.
    _unchanged = 0;
    SchedulerBinding.instance.scheduleFrame();
  }

  /// A frame is painted, and about to be submitted.
  void onFramePainted() {
    final sink = this.sink;
    if (sink == null) {
      return;
    }
    final marks = collect();
    if (listEquals(marks, _last)) {
      if (marks.isEmpty && _unchanged >= _settlingFrames) {
        return;
      }
      _unchanged++;
    } else {
      _unchanged = 0;
      _last = marks;
    }
    sink(marks);
    if (_unchanged < _settlingFrames) {
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  /// Where [boundary], as last painted, shows private tiles, in its own
  /// coordinates: for what draws a picture of it.
  List<Rect> within(RenderRepaintBoundary boundary) {
    // Its layer is what its picture is made of.
    // ignore: invalid_use_of_protected_member
    final layer = boundary.layer;
    return [
      if (layer != null)
        for (final mark in _layers) ?mark._areaIn(layer),
    ];
  }

  /// Where the frame just painted shows private tiles; what is inside another
  /// mark is not said again.
  List<PrivateMark> collect() {
    if (_layers.isEmpty) {
      return const [];
    }
    final marks = <PrivateMark>[];
    for (final layer in _layers) {
      if (layer.mark() case final mark?) {
        marks.add(mark);
      }
    }
    return [
      for (final (index, mark) in marks.indexed)
        if (!marks.indexed.any(
          (other) =>
              other.$1 != index &&
              other.$2.viewId == mark.viewId &&
              _contains(other.$2.rect, mark.rect) &&
              // Of two that are the same, the first.
              (other.$2.rect != mark.rect || other.$1 < index),
        ))
          mark,
    ];
  }

  static bool _contains(Rect outer, Rect inner) =>
      outer.left <= inner.left &&
      outer.top <= inner.top &&
      outer.right >= inner.right &&
      outer.bottom >= inner.bottom;
}

/// The layer of what shows a private tile, over [rect] of it.
class PrivateLayer extends ContainerLayer {
  /// Where it is painted, in its parent layer's coordinates.
  Rect rect = Rect.zero;
  bool isLine = false;
  RenderView? view;

  @override
  void attach(Object owner) {
    super.attach(owner);
    PrivateMarks.instance._layers.add(this);
  }

  @override
  void detach() {
    PrivateMarks.instance._layers.remove(this);
    super.detach();
  }

  /// Where it shows in its view; null if nothing of it does.
  PrivateMark? mark() {
    final area = _areaIn(null);
    return view == null || area == null
        ? null
        : PrivateMark(
            viewId: view!.flutterView.viewId,
            rect: area,
            isLine: isLine,
          );
  }

  /// Where it shows inside [ancestor], or in its view; null if nothing of it
  /// does, or if it is elsewhere.
  Rect? _areaIn(ContainerLayer? ancestor) {
    final path = _pathTo(this, ancestor);
    if (path == null) {
      return null;
    }
    // From the ancestor down.
    final transform = Matrix4.identity();
    var shown = Rect.largest;
    for (var index = path.length - 1; index > 0; index--) {
      final layer = path[index];
      if (layer is OpacityLayer && layer.alpha == 0) {
        return null;
      }
      if (layer.describeClipBounds() case final clip?) {
        shown = shown.intersect(MatrixUtils.transformRect(transform, clip));
      }
      _enter(layer, path[index - 1], transform, ancestor);
    }
    final area = MatrixUtils.transformRect(transform, rect).intersect(shown);
    return area.width <= 0 || area.height <= 0 ? null : area;
  }

  /// [layer], then its parents up to below [ancestor], or to the root; null if
  /// it is not in it.
  static List<ContainerLayer>? _pathTo(
    ContainerLayer layer,
    ContainerLayer? ancestor,
  ) {
    final path = <ContainerLayer>[];
    ContainerLayer? current = layer;
    while (current != null && current != ancestor) {
      path.add(current);
      current = current.parent;
    }
    return current == ancestor ? path : null;
  }

  /// Turns [transform], from the coordinates of [layer]'s parent to those of
  /// [ancestor], into the one from [child]'s.
  ///
  /// The `applyTransform` of these layers is of the frame before: they learn
  /// their own as the scene is built.
  static void _enter(
    ContainerLayer layer,
    ContainerLayer child,
    Matrix4 transform,
    ContainerLayer? ancestor,
  ) {
    switch (layer) {
      case TransformLayer(:final offset, transform: final own):
        transform.translateByDouble(offset.dx, offset.dy, 0, 1);
        if (own != null) {
          transform.multiply(own);
        }
      case FollowerLayer(
        link: LayerLink(:final leader?),
        linkedOffset: final offset,
      ):
        final path = _pathTo(leader, ancestor);
        if (path == null) {
          layer.applyTransform(child, transform);
          return;
        }
        transform.setIdentity();
        for (var index = path.length - 1; index > 0; index--) {
          _enter(path[index], path[index - 1], transform, ancestor);
        }
        transform
          ..translateByDouble(leader.offset.dx, leader.offset.dy, 0, 1)
          ..translateByDouble(offset?.dx ?? 0, offset?.dy ?? 0, 0, 1);
      default:
        layer.applyTransform(child, transform);
    }
  }
}
