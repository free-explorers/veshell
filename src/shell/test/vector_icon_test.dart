import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/icon/glyph_outlines.dart';
import 'package:shell/shared/icon/icon_drawing.dart';
import 'package:shell/shared/icon/vector_icon.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vg;

/// Pixels of [drawing] in white on transparent, as alpha values.
Future<(int, Uint8List)> _render(IconDrawing drawing) async {
  final pixels = drawing.pixels.ceil();
  final picture = drawing.record(color: const ui.Color(0xFFFFFFFF));
  final image = await picture.toImage(pixels, pixels);
  final bytes = await image.toByteData();
  final rgba = bytes!.buffer.asUint8List();
  return (
    pixels,
    Uint8List.fromList([for (var i = 3; i < rgba.length; i += 4) rgba[i]]),
  );
}

vg.VectorInstructions _svg(String content, {String viewBox = '0 0 24 24'}) =>
    vg.parseWithoutOptimizers(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="$viewBox">'
      '$content</svg>',
    );

void main() {
  group('IconDrawing', () {
    test('is sharp where the design is on the pixel grid', () async {
      final bar = _svg('<path d="M3 11H21V13H3Z"/>');
      for (final scale in [1, 2]) {
        final (size, alpha) = await _render(IconDrawing(bar, 24.0 * scale));
        for (var y = 0; y < size; y++) {
          final inside = y >= 11 * scale && y < 13 * scale;
          expect(alpha[y * size + size ~/ 2], inside ? 255 : 0, reason: '$y');
        }
      }
    });

    test('keeps the thickness of what falls between pixels', () async {
      // 1.5 pixels thick: one whole pixel, and half of another.
      final bar = _svg('<path d="M3 10.5H21V12H3Z"/>');
      final (size, alpha) = await _render(IconDrawing(bar, 24));
      expect(alpha[11 * size + 12], 255);
      expect(alpha[10 * size + 12], closeTo(128, 8));
      expect(alpha[12 * size + 12], 0);
    });

    test('centres a design that is not square', () async {
      final wide = _svg('<path d="M0 0H24V12H0Z"/>', viewBox: '0 0 24 12');
      final (size, alpha) = await _render(IconDrawing(wide, 24));
      final rows = [for (var y = 0; y < size; y++) alpha[y * size + 12]];
      expect(rows.indexOf(255), 6);
      expect(rows.lastIndexOf(255), 17);
    });

    test('scales strokes and gradients with the icon', () async {
      final line = _svg('<path d="M3 12H21" stroke="#000" stroke-width="2"/>');
      final (size, alpha) = await _render(IconDrawing(line, 48));
      final rows = [for (var y = 0; y < size; y++) alpha[y * size + 24]];
      expect(rows.where((a) => a == 255), hasLength(4));

      final gradient = _svg(
        '<defs><linearGradient id="g" gradientUnits="userSpaceOnUse" '
        'x1="0" y1="0" x2="24" y2="0"><stop offset="0" stop-color="#000"/>'
        '<stop offset="1" stop-color="#fff"/></linearGradient></defs>'
        '<path d="M0 0H24V24H0Z" fill="url(#g)"/>',
      );
      final image = await IconDrawing(gradient, 48).record().toImage(48, 48);
      final rgba = (await image.toByteData())!.buffer.asUint8List();
      expect(rgba[(24 * 48 + 24) * 4], closeTo(128, 6));
    });

    test('leaves unsupported SVG features to the regular renderer', () {
      expect(isDrawableIcon(_svg('<path d="M3 11H21V13H3Z"/>')), isTrue);
      final text = _svg('<text x="2" y="20" font-size="10">A</text>');
      expect(isDrawableIcon(text), isFalse);
    });
  });

  group('GlyphOutlines and ShellIcon', () {
    // The real font and FontManifest.json, from the test asset bundle: the
    // same lookup the shell does at runtime.
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      GlyphOutlines.instance.reset();
    });

    test('reads a glyph from the icon font', () async {
      final glyph = await GlyphOutlines.instance.outline(MdiIcons.plus);
      expect(glyph, isNotNull);
      // The em box `Icon` lays the glyph out in: 512 by 512 units.
      expect(glyph!.width, 512);
      expect(glyph.height, 512);
      expect(isDrawableIcon(glyph), isTrue);
      // A second lookup is synchronous.
      expect(GlyphOutlines.instance.outline(MdiIcons.plus), same(glyph));
    });

    test('a missing glyph yields null', () async {
      const missing = IconData(
        0x10FFF0,
        fontFamily: 'Material Design Icons',
        fontPackage: 'material_design_icons_flutter',
      );
      expect(await GlyphOutlines.instance.outline(missing), isNull);
    });

    testWidgets('VectorIcon paints nothing outside its square', (tester) async {
      // A square three times its view box, as some theme icons draw (#240).
      final overflowing = vg.parseWithoutOptimizers(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
        '<rect x="-24" y="-24" width="72" height="72"/></svg>',
      );
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox.square(
                dimension: 60,
                child: VectorIcon(
                  instructions: overflowing,
                  size: 20,
                  color: const Color(0xFFFFFFFF),
                ),
              ),
            ),
          ),
        ),
      );
      final alpha = await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        return [for (var i = 3; i < bytes.length; i += 4) bytes[i]];
      });
      for (var y = 0; y < 60; y++) {
        for (var x = 0; x < 60; x++) {
          final inside = x >= 20 && x < 40 && y >= 20 && y < 40;
          expect(alpha![y * 60 + x], inside ? 255 : 0, reason: '($x, $y)');
        }
      }
    });

    testWidgets('ShellIcon draws the glyph with the icon theme', (
      tester,
    ) async {
      Widget icon() => const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: IconTheme(
            data: IconThemeData(size: 30, color: Color(0xFF00FF00)),
            child: ShellIcon(MdiIcons.plus),
          ),
        ),
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(icon());
        await GlyphOutlines.instance.outline(MdiIcons.plus);
      });
      await tester.pump();
      final vector = tester.widget<VectorIcon>(find.byType(VectorIcon));
      expect(vector.size, 30);
      expect(vector.color, const Color(0xFF00FF00));
      expect(tester.getSize(find.byType(ShellIcon)), const Size.square(30));
    });

    testWidgets('ShellIcon falls back to Icon for a glyph it cannot read', (
      tester,
    ) async {
      const missing = IconData(
        0x10FFF0,
        fontFamily: 'Material Design Icons',
        fontPackage: 'material_design_icons_flutter',
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: ShellIcon(missing, size: 20),
          ),
        );
        await GlyphOutlines.instance.outline(missing);
      });
      await tester.pump();
      expect(find.byType(VectorIcon), findsNothing);
      expect(find.byType(Icon), findsOneWidget);
    });
  });
}
