import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vg;

/// Whether [instructions] only use what [IconDrawing] can draw: paths, layers
/// and clips. Masks, text, embedded images, patterns and vertices are drawn by the
/// regular renderer instead.
bool isDrawableIcon(vg.VectorInstructions instructions) {
  if (instructions.width <= 0 || instructions.height <= 0) return false;
  for (final command in instructions.commands) {
    switch (command.type) {
      case vg.DrawCommandType.path:
      case vg.DrawCommandType.saveLayer:
      case vg.DrawCommandType.restore:
      case vg.DrawCommandType.clip:
        break;
      case vg.DrawCommandType.vertices:
      case vg.DrawCommandType.mask:
      case vg.DrawCommandType.text:
      case vg.DrawCommandType.image:
      case vg.DrawCommandType.pattern:
      case vg.DrawCommandType.textPosition:
        return false;
    }
  }
  return true;
}

/// Draws [instructions] in a square of [pixels] physical pixels: scaled to fit
/// and centred, like `BoxFit.contain`.
///
/// Shapes are drawn as they were designed. At a fractional scale their straight
/// edges fall between pixels and are antialiased, which looks soft on a display
/// of large pixels; moving the edges to whole pixels, as font hinters do, makes
/// them sharp but deforms small icons, so it is not done.
class IconDrawing {
  const IconDrawing(this.instructions, this.pixels);

  final vg.VectorInstructions instructions;

  /// Side of the target square, in physical pixels; usually fractional.
  final double pixels;

  ui.Path _path(vg.Path path) {
    final out = ui.Path()
      ..fillType = path.fillType == vg.PathFillType.evenOdd
          ? ui.PathFillType.evenOdd
          : ui.PathFillType.nonZero;
    for (final c in path.commands) {
      if (c is vg.MoveToCommand) {
        out.moveTo(c.x, c.y);
      } else if (c is vg.LineToCommand) {
        out.lineTo(c.x, c.y);
      } else if (c is vg.CubicToCommand) {
        out.cubicTo(c.x1, c.y1, c.x2, c.y2, c.x3, c.y3);
      } else if (c is vg.CloseCommand) {
        out.close();
      }
    }
    return out;
  }

  ui.Shader? _shader(vg.Gradient? gradient) {
    if (gradient == null) return null;
    final colors =
        gradient.colors?.map((c) => ui.Color(c.value)).toList() ??
        const <ui.Color>[];
    if (colors.length < 2) return null;
    final stops = gradient.offsets;
    final tileMode = switch (gradient.tileMode) {
      vg.TileMode.repeated => ui.TileMode.repeated,
      vg.TileMode.mirror => ui.TileMode.mirror,
      vg.TileMode.decal => ui.TileMode.decal,
      vg.TileMode.clamp || null => ui.TileMode.clamp,
    };
    final matrix = gradient.transform?.toMatrix4();
    if (gradient is vg.LinearGradient) {
      return ui.Gradient.linear(
        ui.Offset(gradient.from.x, gradient.from.y),
        ui.Offset(gradient.to.x, gradient.to.y),
        colors,
        stops,
        tileMode,
        matrix,
      );
    }
    if (gradient is vg.RadialGradient) {
      final focal = gradient.focalPoint;
      return ui.Gradient.radial(
        ui.Offset(gradient.center.x, gradient.center.y),
        gradient.radius,
        colors,
        stops,
        tileMode,
        matrix,
        focal == null ? null : ui.Offset(focal.x, focal.y),
      );
    }
    return null;
  }

  ui.Paint _paint(vg.Paint paint, {required bool stroke, ui.Color? color}) {
    final out = ui.Paint()
      ..isAntiAlias = true
      ..blendMode = ui.BlendMode.values.firstWhere(
        (mode) => mode.name == paint.blendMode.name,
        orElse: () => ui.BlendMode.srcOver,
      );
    if (stroke) {
      final s = paint.stroke!;
      out
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = s.width ?? 1
        ..strokeCap = switch (s.cap) {
          vg.StrokeCap.round => ui.StrokeCap.round,
          vg.StrokeCap.square => ui.StrokeCap.square,
          vg.StrokeCap.butt || null => ui.StrokeCap.butt,
        }
        ..strokeJoin = switch (s.join) {
          vg.StrokeJoin.round => ui.StrokeJoin.round,
          vg.StrokeJoin.bevel => ui.StrokeJoin.bevel,
          vg.StrokeJoin.miter || null => ui.StrokeJoin.miter,
        }
        ..strokeMiterLimit = s.miterLimit ?? 4;
      _colorize(out, s.color, s.shader, color);
    } else {
      final f = paint.fill!;
      _colorize(out, f.color, f.shader, color);
    }
    return out;
  }

  void _colorize(
    ui.Paint out,
    vg.Color source,
    vg.Gradient? gradient,
    ui.Color? color,
  ) {
    if (color != null) {
      // A symbol takes its colour from the theme; only the source alpha is
      // kept, as a modulation.
      out.color = color.withValues(
        alpha: color.a * ((source.value >> 24) & 0xFF) / 255,
      );
      return;
    }
    out.color = ui.Color(source.value);
    final shader = _shader(gradient);
    if (shader != null) out.shader = shader;
  }

  /// Draws the icon into [canvas], in physical pixels of the target
  /// square. A non-null [color] replaces every paint colour (symbols).
  void paint(ui.Canvas canvas, {ui.Color? color}) {
    final scale = pixels / math.max(instructions.width, instructions.height);
    canvas
      ..save()
      ..translate(
        (pixels - instructions.width * scale) / 2,
        (pixels - instructions.height * scale) / 2,
      )
      ..scale(scale);
    var saves = 1;
    for (final command in instructions.commands) {
      switch (command.type) {
        case vg.DrawCommandType.path:
          final path = _path(instructions.paths[command.objectId!]);
          final paint = instructions.paints[command.paintId!];
          if (paint.fill != null) {
            canvas.drawPath(path, _paint(paint, stroke: false, color: color));
          }
          if (paint.stroke != null) {
            canvas.drawPath(path, _paint(paint, stroke: true, color: color));
          }
        case vg.DrawCommandType.saveLayer:
          final alpha =
              ((instructions.paints[command.paintId!].fill?.color.value ??
                      0xFF000000) >>
                  24) &
              0xFF;
          canvas.saveLayer(
            null,
            ui.Paint()..color = ui.Color.fromARGB(alpha, 0, 0, 0),
          );
          saves++;
        case vg.DrawCommandType.clip:
          canvas
            ..save()
            ..clipPath(_path(instructions.paths[command.objectId!]));
          saves++;
        case vg.DrawCommandType.restore:
          if (saves > 1) {
            canvas.restore();
            saves--;
          }
        case vg.DrawCommandType.vertices:
        case vg.DrawCommandType.mask:
        case vg.DrawCommandType.text:
        case vg.DrawCommandType.image:
        case vg.DrawCommandType.pattern:
        case vg.DrawCommandType.textPosition:
          break;
      }
    }
    for (; saves > 0; saves--) {
      canvas.restore();
    }
  }

  /// Records the icon as a picture of the target square.
  ui.Picture record({ui.Color? color}) {
    final recorder = ui.PictureRecorder();
    paint(ui.Canvas(recorder), color: color);
    return recorder.endRecording();
  }
}
