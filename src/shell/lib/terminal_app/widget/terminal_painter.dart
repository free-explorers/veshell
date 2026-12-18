import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:shell/terminal_app/model/terminal_palette.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';
import 'package:shell/terminal_app/provider/terminal_font.dart';
import 'package:shell/terminal_app/widget/terminal_atlas.dart';

/// The size of a terminal cell in a font: every column is as wide as the
/// font's `M`, every line as tall as its line, both rounded up to whole device
/// pixels.
///
/// With whole device pixels, every column starts the same distance after the
/// one before it: an advance of 8.4 pixels would place the glyphs 8 or 9
/// pixels apart, and the wide ones (a bold `M`) would touch their neighbour.
@immutable
class TerminalMetrics {
  const TerminalMetrics({
    required this.font,
    required this.fontSize,
    required this.cellWidth,
    required this.cellHeight,
  });

  /// The metrics of [font] at [fontSize], on a screen of [devicePixelRatio].
  factory TerminalMetrics.measure({
    required TerminalFont font,
    required double fontSize,
    double devicePixelRatio = 1,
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
    double devicePixels(double logical) =>
        wholeDevicePixels(logical * devicePixelRatio) / devicePixelRatio;
    final metrics = TerminalMetrics(
      font: font,
      fontSize: fontSize,
      cellWidth: devicePixels(paragraph.maxIntrinsicWidth / 100),
      cellHeight: devicePixels(paragraph.height),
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

/// Paints a [TerminalScreen] the way the GPU draws best: a few batched calls
/// whatever the screen holds.
///
/// 1. The cell backgrounds and a block cursor, as triangles.
/// 2. The straight box-drawing lines and the block elements, as triangles.
/// 3. Every glyph, as sprites of the [TerminalGlyphAtlas] tinted to their
///    colors: one call a page of the atlas.
/// 4. The decorations (underlines, strikeouts) and the other cursor shapes.
///
/// Rectangles are not anti-aliased: a cell is a fraction of a pixel wide, and
/// anti-aliased neighbors would each half-cover the pixel they share, letting
/// the background show through as a seam. The box-drawing, powerline and
/// block-element characters are drawn to the cell, not taken from the font,
/// so that they meet their neighbors exactly: the rectangles as rectangles,
/// the curves and slopes into the atlas once (see [isAtlasShape]), all placed
/// from the cell's pixel-aligned corner so that they line up with each other.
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
    double columnX(int column) => _snap(padding + column * cellWidth, ratio);
    double rowY(int row) => _snap(padding + row * cellHeight, ratio);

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
    final shapes = _shapes..clear();
    final cellRects = _CellRects(metrics, ratio);
    final scale = 1 / ratio;
    atlas.beginFrame();
    // A full texture is started over with this frame's glyphs only.
    for (var attempt = 0; attempt < 2; attempt++) {
      backgrounds.clear();
      decorations.clear();
      shapes.clear();
      for (final sprites in _sprites) {
        sprites.clear();
      }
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
          if (run.single) {
            // One character, possibly wide, possibly a drawn shape.
            final underCursor =
                cursorRow &&
                run.column <= screen.cursorColumn &&
                screen.cursorColumn < run.column + run.width;
            final color = underCursor ? onCursorColor : foreground;
            final rune = text.length == 1 ? text.codeUnitAt(0) : -1;
            final cellRight = columnX(run.column + 1);
            if (cellRects.add(
              shapes,
              rune,
              left,
              top,
              cellRight,
              bottom,
              color,
            )) {
              continue;
            }
            // A shape is drawn for the size of its cell, which varies by a
            // pixel from column to column.
            final glyph = isAtlasShape(rune)
                ? atlas.shape(
                    rune,
                    ((cellRight - left) * ratio).round(),
                    ((bottom - top) * ratio).round(),
                  )
                : atlas.glyph(text, run.flags);
            if (glyph == null) {
              full = true;
            } else if (!identical(glyph, TerminalGlyphAtlas.deferred)) {
              _spritesOf(glyph.page).add(
                glyph.rect,
                scale,
                left,
                top,
                glyph.color ? 0xFFFFFFFF : color,
              );
            }
            continue;
          }
          // One character a column, looked up without allocating.
          for (var index = 0; index < text.length; index++) {
            final unit = text.codeUnitAt(index);
            if (unit == 0x20) {
              continue;
            }
            final column = run.column + index;
            final x = columnX(column);
            final color = cursorRow && column == screen.cursorColumn
                ? onCursorColor
                : foreground;
            final TerminalGlyph? glyph;
            if (unit < 0x80) {
              glyph = atlas.ascii(unit, run.flags);
            } else {
              final cellRight = columnX(column + 1);
              if (cellRects.add(
                shapes,
                unit,
                x,
                top,
                cellRight,
                bottom,
                color,
              )) {
                continue;
              }
              glyph = isAtlasShape(unit)
                  ? atlas.shape(
                      unit,
                      ((cellRight - x) * ratio).round(),
                      ((bottom - top) * ratio).round(),
                    )
                  : atlas.unit(unit, run.flags);
            }
            if (glyph == null) {
              full = true;
              continue;
            }
            if (identical(glyph, TerminalGlyphAtlas.deferred)) {
              continue;
            }
            _spritesOf(
              glyph.page,
            ).add(glyph.rect, scale, x, top, glyph.color ? 0xFFFFFFFF : color);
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
    shapes.draw(canvas);
    atlas
      ..flush()
      ..endFrame();
    var page = 0;
    for (final image in atlas.pages) {
      if (image != null && page < _sprites.length) {
        _sprites[page].draw(canvas, image);
      }
      page++;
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

/// [pixels] rounded up to a whole number; a value a hair over one, from
/// floating-point error, stays that number.
int wholeDevicePixels(double pixels) => (pixels - 1e-3).ceil();

/// [value] rounded to the device pixels of [ratio].
double _snap(double value, double ratio) =>
    (value * ratio).roundToDouble() / ratio;

/// The straight box-drawing lines and the block elements, drawn to their
/// cell as rectangles: placed from the cell's pixel-aligned corner by the
/// cell size of [metrics], the same in every cell, so that a line meets the
/// next cell's exactly.
class _CellRects {
  _CellRects(this.metrics, this.ratio)
    : _weights = [lineWeight(metrics, 1), lineWeight(metrics, 2)] {
    for (final weight in _weights) {
      _insetsX.add(_snap((metrics.cellWidth - weight) / 2, ratio));
      _insetsY.add(_snap((metrics.cellHeight - weight) / 2, ratio));
    }
  }

  final TerminalMetrics metrics;

  /// Device pixels a logical one.
  final double ratio;

  /// A light then a heavy line's thickness, and where it starts across and
  /// down the cell.
  final List<double> _weights;
  final _insetsX = <double>[];
  final _insetsY = <double>[];

  /// Adds the rectangles of [rune] in the cell [left], [top], [right],
  /// [bottom] to [shapes], when it is one of these characters.
  bool add(
    _Triangles shapes,
    int rune,
    double left,
    double top,
    double right,
    double bottom,
    int color,
  ) {
    if (rune < 0x2500 || rune > 0x259F) {
      return false;
    }
    final width = metrics.cellWidth;
    final height = metrics.cellHeight;
    switch (rune) {
      // Block elements: the upper half, the lower eighths and the full block,
      // the left eighths, the right half, the upper and right eighths.
      case 0x2580:
        shapes.rect(left, top, right, top + _snap(height / 2, ratio), color);
      case >= 0x2581 && <= 0x2588:
        final up = 1 - (rune - 0x2580) / 8;
        shapes.rect(
          left,
          top + _snap(height * up, ratio),
          right,
          bottom,
          color,
        );
      case >= 0x2589 && <= 0x258F:
        final across = (0x2590 - rune) / 8;
        shapes.rect(
          left,
          top,
          left + _snap(width * across, ratio),
          bottom,
          color,
        );
      case 0x2590:
        shapes.rect(left + _snap(width / 2, ratio), top, right, bottom, color);
      case 0x2594:
        shapes.rect(left, top, right, top + _snap(height / 8, ratio), color);
      case 0x2595:
        shapes.rect(
          left + _snap(width * 7 / 8, ratio),
          top,
          right,
          bottom,
          color,
        );
      default:
        final lines = _boxLines[rune];
        if (lines == null) {
          return false;
        }
        // The arms meet at a square as thick as they are: no notch.
        final (arms, heavy) = lines;
        final index = heavy ? 1 : 0;
        final weight = _weights[index];
        final x = left + _insetsX[index];
        final y = top + _insetsY[index];
        if (arms & _up != 0) {
          shapes.rect(x, top, x + weight, y + weight, color);
        }
        if (arms & _down != 0) {
          shapes.rect(x, y, x + weight, bottom, color);
        }
        if (arms & _left != 0) {
          shapes.rect(left, y, x + weight, y + weight, color);
        }
        if (arms & _right != 0) {
          shapes.rect(x, y, right, y + weight, color);
        }
    }
    return true;
  }
}

const _up = 1;
const _right = 2;
const _down = 4;
const _left = 8;

/// The box-drawing lines: the arms from the cell's center ([_up], [_right],
/// [_down], [_left]), all light or all heavy.
const _boxLines = <int, (int, bool)>{
  0x2500: (_right | _left, false), // ─
  0x2501: (_right | _left, true), // ━
  0x2502: (_up | _down, false), // │
  0x2503: (_up | _down, true), // ┃
  0x250C: (_right | _down, false), // ┌
  0x250F: (_right | _down, true), // ┏
  0x2510: (_down | _left, false), // ┐
  0x2513: (_down | _left, true), // ┓
  0x2514: (_up | _right, false), // └
  0x2517: (_up | _right, true), // ┗
  0x2518: (_up | _left, false), // ┘
  0x251B: (_up | _left, true), // ┛
  0x251C: (_up | _right | _down, false), // ├
  0x2523: (_up | _right | _down, true), // ┣
  0x2524: (_up | _down | _left, false), // ┤
  0x252B: (_up | _down | _left, true), // ┫
  0x252C: (_right | _down | _left, false), // ┬
  0x2533: (_right | _down | _left, true), // ┳
  0x2534: (_up | _right | _left, false), // ┴
  0x253B: (_up | _right | _left, true), // ┻
  0x253C: (_up | _right | _down | _left, false), // ┼
  0x254B: (_up | _right | _down | _left, true), // ╋
  0x2574: (_left, false), // ╴
  0x2575: (_up, false), // ╵
  0x2576: (_right, false), // ╶
  0x2577: (_down, false), // ╷
};

/// A line's thickness in the cells of [metrics]: one pixel at the usual
/// sizes, more in larger cells; twice that when heavy.
double lineWeight(TerminalMetrics metrics, int weight) =>
    weight * math.max(1, (metrics.cellWidth / 8).roundToDouble());

/// Whether [rune] is a character drawn to the cell that is not made of
/// rectangles, which the atlas rasterizes once, anti-aliased, with
/// [paintAtlasShape]: the rounded corners and the powerline arrows.
bool isAtlasShape(int rune) =>
    (rune >= 0x256D && rune <= 0x2570) || rune == 0xE0B0 || rune == 0xE0B2;

/// Paints the shape of [rune] ([isAtlasShape]) in white on [canvas], in a
/// cell of [size] from the origin, in logical pixels of the cells of
/// [metrics]: its lines where [_CellRects] puts the straight ones.
void paintAtlasShape(
  Canvas canvas,
  int rune,
  TerminalMetrics metrics,
  Size size,
  double ratio,
) {
  final paint = Paint()..color = const Color(0xFFFFFFFF);
  final Size(:width, :height) = size;
  switch (rune) {
    // Powerline: the solid right and left arrows.
    case 0xE0B0:
      canvas.drawPath(
        Path()
          ..moveTo(0, 0)
          ..lineTo(width, height / 2)
          ..lineTo(0, height)
          ..close(),
        paint,
      );
    case 0xE0B2:
      canvas.drawPath(
        Path()
          ..moveTo(width, 0)
          ..lineTo(0, height / 2)
          ..lineTo(width, height)
          ..close(),
        paint,
      );
    default:
      // The rounded corners ╭ ╮ ╯ ╰: a light line from two edges' middles,
      // bent along a quarter circle.
      final weight = lineWeight(metrics, 1);
      final x = _snap((metrics.cellWidth - weight) / 2, ratio) + weight / 2;
      final y = _snap((metrics.cellHeight - weight) / 2, ratio) + weight / 2;
      final radius = math.min(metrics.cellWidth, metrics.cellHeight) / 2;
      final (towardsRight, towardsDown) = switch (rune) {
        0x256D => (true, true), // ╭
        0x256E => (false, true), // ╮
        0x256F => (false, false), // ╯
        _ => (true, false), // ╰
      };
      final edgeX = towardsRight ? width : 0.0;
      final edgeY = towardsDown ? height : 0.0;
      final horizontalSign = towardsRight ? 1 : -1;
      final verticalSign = towardsDown ? 1 : -1;
      canvas.drawPath(
        Path()
          ..moveTo(x, edgeY)
          ..lineTo(x, y + verticalSign * radius)
          ..arcToPoint(
            Offset(x + horizontalSign * radius, y),
            radius: Radius.circular(radius),
            clockwise: towardsRight == towardsDown,
          )
          ..lineTo(edgeX, y),
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = weight,
      );
  }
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
final _shapes = _Triangles();

/// The sprites of each page of the atlas.
final _sprites = <_Sprites>[];

_Sprites _spritesOf(int page) {
  while (_sprites.length <= page) {
    _sprites.add(_Sprites());
  }
  return _sprites[page];
}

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
