import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:shell/terminal_app/model/terminal_palette.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';
import 'package:shell/terminal_app/provider/terminal_font.dart';
import 'package:shell/terminal_app/widget/terminal_atlas.dart';

/// The size of a terminal cell in a font: every column is as wide as the
/// font's `M`, every line as tall as its line.
@immutable
class TerminalMetrics {
  const TerminalMetrics({
    required this.font,
    required this.fontSize,
    required this.cellWidth,
    required this.cellHeight,
  });

  /// The metrics of [font] at [fontSize].
  factory TerminalMetrics.measure({
    required TerminalFont font,
    double fontSize = 14,
  }) {
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(fontFamily: font.family, fontSize: fontSize),
          )
          ..pushStyle(
            ui.TextStyle(
              fontFamily: font.family,
              fontFamilyFallback: font.fallback,
              fontSize: fontSize,
            ),
          )
          ..addText('M' * 100);
    final paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    final metrics = TerminalMetrics(
      font: font,
      fontSize: fontSize,
      cellWidth: paragraph.maxIntrinsicWidth / 100,
      cellHeight: paragraph.height.ceilToDouble(),
    );
    paragraph.dispose();
    return metrics;
  }

  final TerminalFont font;
  final double fontSize;
  final double cellWidth;
  final double cellHeight;

  /// The space around the grid, inside the tile.
  static const padding = 6.0;

  /// The columns and rows of a grid in [size].
  (int columns, int rows) gridOf(Size size) => (
    math.max(1, ((size.width - 2 * padding) / cellWidth).floor()),
    math.max(1, ((size.height - 2 * padding) / cellHeight).floor()),
  );

  /// The cell under [position], in the tile, clamped to the grid, and whether
  /// it is on the cell's right half.
  ({int column, int row, bool right}) cellAt(
    Offset position,
    int columns,
    int rows,
  ) {
    final x = (position.dx - padding) / cellWidth;
    final y = (position.dy - padding) / cellHeight;
    final column = x.floor().clamp(0, math.max(0, columns - 1)).toInt();
    return (
      column: column,
      row: y.floor().clamp(0, math.max(0, rows - 1)).toInt(),
      right: x - column >= 0.5,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TerminalMetrics &&
      other.font == font &&
      other.fontSize == fontSize &&
      other.cellWidth == cellWidth &&
      other.cellHeight == cellHeight;

  @override
  int get hashCode => Object.hash(font, fontSize, cellWidth, cellHeight);
}

/// Paints a [TerminalScreen] the way the GPU draws best: three batched calls
/// whatever the screen holds.
///
/// 1. The cell backgrounds and a block cursor, as triangles.
/// 2. Every glyph, as sprites of the [TerminalGlyphAtlas] tinted to their
///    colors.
/// 3. The decorations (underlines, strikeouts) and the other cursor shapes.
///
/// Rectangles are not anti-aliased: a cell is a fraction of a pixel wide, and
/// anti-aliased neighbors would each half-cover the pixel they share, letting
/// the background show through as a seam. The powerline and block-element
/// characters are drawn to the cell, not taken from the font, so that they
/// meet their neighbors exactly.
class TerminalPainter extends CustomPainter {
  TerminalPainter({
    required this.screen,
    required this.metrics,
    required this.atlas,
    required this.palette,
    required this.focused,
    required this.link,
    required Listenable repaint,
  }) : super(repaint: Listenable.merge([repaint, atlas]));

  final TerminalScreen screen;
  final TerminalMetrics metrics;
  final TerminalGlyphAtlas atlas;
  final TerminalPalette palette;

  /// The terminal has the keyboard: the cursor is filled.
  final bool focused;

  /// The link under the pointer, underlined.
  final TerminalLink? link;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = palette.background);
    const padding = TerminalMetrics.padding;
    final cellWidth = metrics.cellWidth;
    final cellHeight = metrics.cellHeight;
    final ratio = atlas.devicePixelRatio;
    double snap(double value) => (value * ratio).roundToDouble() / ratio;
    double columnX(int column) => snap(padding + column * cellWidth);
    double rowY(int row) => snap(padding + row * cellHeight);

    final cursorRun = screen.runAt(screen.cursorRow, screen.cursorColumn);
    final cursorVisible =
        screen.cursorShape != TerminalCursorShape.hidden &&
        screen.cursorRow >= 0 &&
        screen.cursorRow < screen.rows;
    final cursorColumns =
        cursorRun != null && cursorRun.has(TerminalRunFlags.wide) ? 2 : 1;
    final cursorRect = Rect.fromLTRB(
      columnX(screen.cursorColumn),
      rowY(screen.cursorRow),
      columnX(screen.cursorColumn + cursorColumns),
      rowY(screen.cursorRow + 1),
    );
    final filledCursor =
        cursorVisible &&
        focused &&
        screen.cursorShape == TerminalCursorShape.block;
    final cursorColor = palette.cursor.toARGB32();
    final onCursorColor = palette.background.toARGB32();

    final backgrounds = _backgrounds..clear();
    final decorations = _decorations..clear();
    final sprites = _sprites..clear();
    final shapes = <(Path, int)>[];
    final scale = 1 / ratio;
    atlas.beginFrame();
    // A full texture is started over with this frame's glyphs only.
    for (var attempt = 0; attempt < 2; attempt++) {
      backgrounds.clear();
      decorations.clear();
      sprites.clear();
      shapes.clear();
      var full = false;
      for (var row = 0; row < screen.lines.length; row++) {
        final top = rowY(row);
        final bottom = rowY(row + 1);
        final cursorRow = filledCursor && row == screen.cursorRow;
        for (final run in screen.lines[row]) {
          final left = columnX(run.column);
          final right = columnX(run.column + run.width);
          if (run.background >= 0) {
            backgrounds.rect(
              left,
              top,
              right,
              bottom,
              0xFF000000 | run.background,
            );
          }
          if (run.flags & _decorationFlags != 0) {
            _decorate(decorations, run, left, right, top, bottom);
          }
          final foreground = 0xFF000000 | run.foreground;
          final text = run.text;
          if (run.has(TerminalRunFlags.wide) || text.codeUnitAt(0) > 0x7f) {
            // One character, possibly wide, possibly a drawn shape.
            final underCursor =
                cursorRow &&
                run.column <= screen.cursorColumn &&
                screen.cursorColumn < run.column + run.width;
            final color = underCursor ? onCursorColor : foreground;
            final shape = _cellShape(
              text,
              Rect.fromLTRB(left, top, columnX(run.column + 1), bottom),
            );
            if (shape != null) {
              shapes.add((shape, color));
              continue;
            }
            final slot = atlas.slot(text, run.flags);
            if (slot == null) {
              full = true;
            } else if (!identical(slot, TerminalGlyphAtlas.deferred)) {
              sprites.add(
                slot,
                scale,
                left,
                top,
                isColorGlyph(text) ? 0xFFFFFFFF : color,
              );
            }
            continue;
          }
          // ASCII: one glyph a column, looked up without allocating.
          for (var index = 0; index < text.length; index++) {
            final unit = text.codeUnitAt(index);
            if (unit == 0x20) {
              continue;
            }
            final column = run.column + index;
            final slot = atlas.asciiSlot(unit, run.flags);
            if (slot == null) {
              full = true;
              continue;
            }
            if (identical(slot, TerminalGlyphAtlas.deferred)) {
              continue;
            }
            sprites.add(
              slot,
              scale,
              columnX(column),
              top,
              cursorRow && column == screen.cursorColumn
                  ? onCursorColor
                  : foreground,
            );
          }
        }
      }
      if (!full) {
        break;
      }
      atlas.reset();
    }
    if (filledCursor) {
      backgrounds.rect(
        cursorRect.left,
        cursorRect.top,
        cursorRect.right,
        cursorRect.bottom,
        cursorColor,
      );
    }

    backgrounds.draw(canvas);
    final shapePaint = Paint();
    for (final (path, color) in shapes) {
      canvas.drawPath(path, shapePaint..color = Color(color));
    }
    atlas
      ..flush()
      ..endFrame();
    final image = atlas.image;
    if (image != null) {
      sprites.draw(canvas, image);
    }
    if (cursorVisible && !filledCursor) {
      _cursorShape(decorations, cursorRect, cursorColor);
    }
    decorations.draw(canvas);

    final link = this.link;
    if (link != null && link.row < screen.rows) {
      final y = rowY(link.row + 1) - 1.5;
      canvas.drawLine(
        Offset(columnX(link.start), y),
        Offset(columnX(link.end), y),
        Paint()
          ..color = palette.cursor
          ..strokeWidth = 1,
      );
    }

    _paintScrollPosition(canvas, size);
  }

  /// The run's underlines and strikeout, in its color.
  void _decorate(
    _Triangles decorations,
    TerminalRun run,
    double left,
    double right,
    double top,
    double bottom,
  ) {
    final color = 0xFF000000 | run.foreground;
    if (run.has(TerminalRunFlags.underline)) {
      decorations.rect(left, bottom - 2, right, bottom - 1, color);
    }
    if (run.has(TerminalRunFlags.doubleUnderline)) {
      decorations
        ..rect(left, bottom - 4, right, bottom - 3, color)
        ..rect(left, bottom - 2, right, bottom - 1, color);
    }
    if (run.has(TerminalRunFlags.undercurl)) {
      // A square wave: a dash every two pixels, alternating heights.
      var up = false;
      for (var x = left; x < right; x += 2) {
        final y = up ? bottom - 3 : bottom - 2;
        decorations.rect(x, y, math.min(x + 2, right), y + 1, color);
        up = !up;
      }
    }
    if (run.has(TerminalRunFlags.strikeout)) {
      final middle = ((top + bottom) / 2).roundToDouble();
      decorations.rect(left, middle, right, middle + 1, color);
    }
  }

  void _cursorShape(_Triangles decorations, Rect rect, int color) {
    final shape = focused ? screen.cursorShape : TerminalCursorShape.hollow;
    switch (shape) {
      case TerminalCursorShape.hollow:
        decorations
          ..rect(rect.left, rect.top, rect.right, rect.top + 1, color)
          ..rect(rect.left, rect.bottom - 1, rect.right, rect.bottom, color)
          ..rect(rect.left, rect.top, rect.left + 1, rect.bottom, color)
          ..rect(rect.right - 1, rect.top, rect.right, rect.bottom, color);
      case TerminalCursorShape.beam:
        decorations.rect(
          rect.left,
          rect.top,
          rect.left + 2,
          rect.bottom,
          color,
        );
      case TerminalCursorShape.underline:
        decorations.rect(
          rect.left,
          rect.bottom - 2,
          rect.right,
          rect.bottom,
          color,
        );
      case TerminalCursorShape.block || TerminalCursorShape.hidden:
        break;
    }
  }

  /// Where the view is in the scrollback, while it is scrolled back.
  void _paintScrollPosition(Canvas canvas, Size size) {
    if (screen.displayOffset == 0 || screen.historySize == 0) {
      return;
    }
    final total = screen.historySize + screen.rows;
    final extent = size.height - 8;
    final thumb = math.max<double>(24, extent * screen.rows / total);
    final top =
        4 +
        (extent - thumb) *
            (1 - screen.displayOffset / screen.historySize.clamp(1, total));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width - 6, top, 3, thumb),
        const Radius.circular(1.5),
      ),
      Paint()..color = palette.foreground.withValues(alpha: 0.4),
    );
  }

  @override
  bool shouldRepaint(TerminalPainter oldDelegate) =>
      oldDelegate.screen != screen ||
      oldDelegate.metrics != metrics ||
      oldDelegate.atlas != atlas ||
      oldDelegate.palette != palette ||
      oldDelegate.focused != focused ||
      oldDelegate.link?.uri != link?.uri ||
      oldDelegate.link?.row != link?.row ||
      oldDelegate.link?.start != link?.start;
}

/// The shape of [text] when it is a character drawn to its [cell] rather
/// than taken from the font: the powerline separators and the block
/// elements, which must meet their neighbors exactly.
Path? _cellShape(String text, Rect cell) {
  if (text.length != 1) {
    return null;
  }
  final rune = text.codeUnitAt(0);
  final Rect(:left, :top, :right, :bottom, :width, :height) = cell;
  Path rect(double l, double t, double r, double b) =>
      Path()..addRect(Rect.fromLTRB(l, t, r, b));
  double down(double fraction) => (top + height * fraction).roundToDouble();
  double across(double fraction) => (left + width * fraction).roundToDouble();
  return switch (rune) {
    // Powerline: the solid right and left arrows.
    0xE0B0 =>
      Path()
        ..moveTo(left, top)
        ..lineTo(right, (top + bottom) / 2)
        ..lineTo(left, bottom)
        ..close(),
    0xE0B2 =>
      Path()
        ..moveTo(right, top)
        ..lineTo(left, (top + bottom) / 2)
        ..lineTo(right, bottom)
        ..close(),
    // Block elements: the upper half, the lower eighths and the full block,
    // the left eighths, the right half, the upper and right eighths.
    0x2580 => rect(left, top, right, down(0.5)),
    >= 0x2581 && <= 0x2588 => rect(
      left,
      down(1 - (rune - 0x2580) / 8),
      right,
      bottom,
    ),
    >= 0x2589 && <= 0x258F => rect(
      left,
      top,
      across((0x2590 - rune) / 8),
      bottom,
    ),
    0x2590 => rect(across(0.5), top, right, bottom),
    0x2594 => rect(left, top, right, down(1 / 8)),
    0x2595 => rect(across(7 / 8), top, right, bottom),
    0x256D || 0x256E || 0x256F || 0x2570 => _roundedCorner(rune, cell),
    _ => switch (_boxLines[rune]) {
      final arms? => _boxShape(arms, cell),
      null => null,
    },
  };
}

/// The box-drawing lines from the cell's center: up, right, down, left, each
/// none (0), light (1) or heavy (2).
const _boxLines = <int, (int, int, int, int)>{
  0x2500: (0, 1, 0, 1), // ─
  0x2501: (0, 2, 0, 2), // ━
  0x2502: (1, 0, 1, 0), // │
  0x2503: (2, 0, 2, 0), // ┃
  0x250C: (0, 1, 1, 0), // ┌
  0x250F: (0, 2, 2, 0), // ┏
  0x2510: (0, 0, 1, 1), // ┐
  0x2513: (0, 0, 2, 2), // ┓
  0x2514: (1, 1, 0, 0), // └
  0x2517: (2, 2, 0, 0), // ┗
  0x2518: (1, 0, 0, 1), // ┘
  0x251B: (2, 0, 0, 2), // ┛
  0x251C: (1, 1, 1, 0), // ├
  0x2523: (2, 2, 2, 0), // ┣
  0x2524: (1, 0, 1, 1), // ┤
  0x252B: (2, 0, 2, 2), // ┫
  0x252C: (0, 1, 1, 1), // ┬
  0x2533: (0, 2, 2, 2), // ┳
  0x2534: (1, 1, 0, 1), // ┴
  0x253B: (2, 2, 0, 2), // ┻
  0x253C: (1, 1, 1, 1), // ┼
  0x254B: (2, 2, 2, 2), // ╋
  0x2574: (0, 0, 0, 1), // ╴
  0x2575: (1, 0, 0, 0), // ╵
  0x2576: (0, 1, 0, 0), // ╶
  0x2577: (0, 0, 1, 0), // ╷
};

/// A line's thickness in [cell]: one pixel at the usual sizes, more in
/// larger cells; twice that when heavy.
double _lineWeight(Rect cell, int weight) =>
    weight * math.max(1, (cell.width / 8).roundToDouble());

Path _boxShape((int, int, int, int) arms, Rect cell) {
  final (up, right, down, left) = arms;
  final heaviest = [up, right, down, left].reduce(math.max);
  final path = Path();
  // Each arm reaches over the joint, as thick as the heaviest line: the
  // lines meet without a notch.
  final joint = _lineWeight(cell, heaviest);
  final jointX = (cell.center.dx - joint / 2).roundToDouble();
  final jointY = (cell.center.dy - joint / 2).roundToDouble();
  if (up > 0) {
    final weight = _lineWeight(cell, up);
    final x = (cell.center.dx - weight / 2).roundToDouble();
    path.addRect(Rect.fromLTRB(x, cell.top, x + weight, jointY + joint));
  }
  if (down > 0) {
    final weight = _lineWeight(cell, down);
    final x = (cell.center.dx - weight / 2).roundToDouble();
    path.addRect(Rect.fromLTRB(x, jointY, x + weight, cell.bottom));
  }
  if (left > 0) {
    final weight = _lineWeight(cell, left);
    final y = (cell.center.dy - weight / 2).roundToDouble();
    path.addRect(Rect.fromLTRB(cell.left, y, jointX + joint, y + weight));
  }
  if (right > 0) {
    final weight = _lineWeight(cell, right);
    final y = (cell.center.dy - weight / 2).roundToDouble();
    path.addRect(Rect.fromLTRB(jointX, y, cell.right, y + weight));
  }
  return path;
}

/// The rounded corners ╭ ╮ ╯ ╰: a light line from two edges' middles, bent
/// along a quarter circle, as a filled outline.
Path _roundedCorner(int rune, Rect cell) {
  final weight = _lineWeight(cell, 1);
  final x = (cell.center.dx - weight / 2).roundToDouble() + weight / 2;
  final y = (cell.center.dy - weight / 2).roundToDouble() + weight / 2;
  final radius = math.min(cell.width, cell.height) / 2;
  final (towardsRight, towardsDown) = switch (rune) {
    0x256D => (true, true), // ╭
    0x256E => (false, true), // ╮
    0x256F => (false, false), // ╯
    _ => (true, false), // ╰
  };
  final edgeX = towardsRight ? cell.right : cell.left;
  final edgeY = towardsDown ? cell.bottom : cell.top;
  final horizontalSign = towardsRight ? 1 : -1;
  final verticalSign = towardsDown ? 1 : -1;
  final centerline = Path()
    ..moveTo(x, edgeY)
    ..lineTo(x, y + verticalSign * radius)
    ..arcToPoint(
      Offset(x + horizontalSign * radius, y),
      radius: Radius.circular(radius),
      clockwise: towardsRight == towardsDown,
    )
    ..lineTo(edgeX, y);
  return _strokeOutline(centerline, weight);
}

/// A [centerline] thickened to [weight], as a path to fill: offset copies of
/// it, sampled finely, joined at both ends.
Path _strokeOutline(Path centerline, double weight) {
  final outline = Path();
  for (final metric in centerline.computeMetrics()) {
    final steps = math.max(2, metric.length.ceil() * 2);
    final outer = <Offset>[];
    final inner = <Offset>[];
    for (var step = 0; step <= steps; step++) {
      final tangent = metric.getTangentForOffset(metric.length * step / steps);
      if (tangent == null) {
        continue;
      }
      final normal =
          Offset(-tangent.vector.dy, tangent.vector.dx) * (weight / 2);
      outer.add(tangent.position + normal);
      inner.add(tangent.position - normal);
    }
    outline.addPolygon([...outer, ...inner.reversed], true);
  }
  return outline;
}

const int _decorationFlags =
    TerminalRunFlags.underline |
    TerminalRunFlags.doubleUnderline |
    TerminalRunFlags.undercurl |
    TerminalRunFlags.strikeout;

// The frame's geometry, reused from frame to frame: a full screen is
// thousands of cells.
final _backgrounds = _Triangles();
final _decorations = _Triangles();
final _sprites = _Sprites();

/// A growable list of floats, without boxing them.
class _Floats {
  Float32List _data = Float32List(1024);
  int length = 0;

  void add4(double a, double b, double c, double d) {
    if (length + 4 > _data.length) {
      _data = Float32List(_data.length * 2)..setAll(0, _data);
    }
    _data
      ..[length] = a
      ..[length + 1] = b
      ..[length + 2] = c
      ..[length + 3] = d;
    length += 4;
  }

  Float32List get view => Float32List.sublistView(_data, 0, length);
}

/// A growable list of 32-bit colors.
class _Colors {
  Int32List _data = Int32List(1024);
  int length = 0;

  void add(int color, [int times = 1]) {
    if (length + times > _data.length) {
      _data = Int32List(_data.length * 2)..setAll(0, _data);
    }
    for (var index = 0; index < times; index++) {
      _data[length++] = color;
    }
  }

  Int32List get view => Int32List.sublistView(_data, 0, length);
}

/// Colored rectangles, batched into one draw of triangles.
class _Triangles {
  final _positions = _Floats();
  final _colors = _Colors();

  void clear() {
    _positions.length = 0;
    _colors.length = 0;
  }

  void rect(double left, double top, double right, double bottom, int color) {
    _positions
      ..add4(left, top, right, top)
      ..add4(left, bottom, right, top)
      ..add4(right, bottom, left, bottom);
    _colors.add(color, 6);
  }

  void draw(Canvas canvas) {
    if (_colors.length == 0) {
      return;
    }
    final vertices = ui.Vertices.raw(
      VertexMode.triangles,
      _positions.view,
      colors: _colors.view,
    );
    canvas.drawVertices(vertices, BlendMode.src, Paint()..isAntiAlias = false);
    vertices.dispose();
  }
}

/// Glyph sprites of the atlas, batched into one draw.
class _Sprites {
  final _transforms = _Floats();
  final _rects = _Floats();
  final _colors = _Colors();

  void clear() {
    _transforms.length = 0;
    _rects.length = 0;
    _colors.length = 0;
  }

  void add(Rect slot, double scale, double x, double y, int color) {
    _transforms.add4(scale, 0, x, y);
    _rects.add4(slot.left, slot.top, slot.right, slot.bottom);
    _colors.add(color);
  }

  void draw(Canvas canvas, ui.Image atlas) {
    if (_colors.length == 0) {
      return;
    }
    canvas.drawRawAtlas(
      atlas,
      _transforms.view,
      _rects.view,
      _colors.view,
      BlendMode.modulate,
      null,
      Paint()..filterQuality = FilterQuality.low,
    );
  }
}
