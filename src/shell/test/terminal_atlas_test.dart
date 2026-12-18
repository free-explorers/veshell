import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/terminal_app/model/terminal_palette.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';
import 'package:shell/terminal_app/provider/terminal_font.dart';
import 'package:shell/terminal_app/widget/terminal_atlas.dart';
import 'package:shell/terminal_app/widget/terminal_painter.dart';

import 'terminal_update_bytes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final metrics = TerminalMetrics.measure(
    font: TerminalFont(family: 'monospace', fallback: const []),
    fontSize: 15,
  );

  /// Wide ideographs, each never seen before.
  Iterable<String> ideographs(int count, {int from = 0}) => [
    for (var index = from; index < from + count; index++)
      String.fromCharCode(0x4E00 + index),
  ];

  test('new glyphs fill a new page, the full ones are left as they are', () {
    final atlas = TerminalGlyphAtlas(metrics: metrics, devicePixelRatio: 2);
    addTearDown(atlas.dispose);
    final perPage =
        (TerminalGlyphAtlas.width ~/ (3 * atlas.cellWidth)) *
        (atlas.pageHeight ~/ atlas.cellHeight);
    final glyphs = <TerminalGlyph>[];
    var from = 0;
    while (glyphs.length <= perPage) {
      atlas.beginFrame();
      for (final text in ideographs(
        TerminalGlyphAtlas.newGlyphsPerFrame,
        from: from,
      )) {
        glyphs.add(atlas.glyph(text, TerminalRunFlags.wide)!);
      }
      from += TerminalGlyphAtlas.newGlyphsPerFrame;
      atlas.flush();
    }
    expect(glyphs.first.page, 0);
    expect(glyphs.last.page, 1);
    expect(atlas.pages.length, 2);
    final first = atlas.pages.first;

    atlas
      ..beginFrame()
      ..glyph(String.fromCharCode(0x4E00 + from), TerminalRunFlags.wide)
      ..flush();
    expect(identical(atlas.pages.first, first), isTrue);
    expect(atlas.pages.last!.height, lessThanOrEqualTo(atlas.pageHeight));
  });

  test('a character is one glyph, its color known once', () {
    final atlas = TerminalGlyphAtlas(metrics: metrics, devicePixelRatio: 1);
    addTearDown(atlas.dispose);
    atlas.beginFrame();
    final glyph = atlas.glyph('日', TerminalRunFlags.wide)!;
    expect(atlas.glyph('日', TerminalRunFlags.wide), same(glyph));
    expect(atlas.glyph('日', 0), isNot(same(glyph)));
    expect(glyph.color, isFalse);
    expect(atlas.glyph('😀', TerminalRunFlags.wide)!.color, isTrue);
    expect(atlas.glyph('e\u0301', 0), same(atlas.glyph('e\u0301', 0)));
    expect(atlas.ascii(0x41, 0), same(atlas.glyph('A', 0)));
  });

  test('a shape is drawn for each size of cell it is in', () {
    final atlas = TerminalGlyphAtlas(metrics: metrics, devicePixelRatio: 1);
    addTearDown(atlas.dispose);
    atlas.beginFrame();
    final height = atlas.cellHeight;
    final corner = atlas.shape(0x256D, 10, height)!;
    expect(corner.rect.size, Size(10, height.toDouble()));
    expect(atlas.shape(0x256D, 10, height), same(corner));
    expect(atlas.shape(0x256D, 11, height), isNot(same(corner)));
    // Sizes that would spill into another field of a packed key do not
    // meet another shape's.
    expect(
      atlas.shape(0x256E, 4096, height),
      isNot(same(atlas.shape(0x256D, 4096 + (1 << 12), height))),
    );
    atlas.flush();
    expect(atlas.pages.single, isNotNull);
  });

  test('a full atlas says so', () {
    final atlas = TerminalGlyphAtlas(metrics: metrics, devicePixelRatio: 4);
    addTearDown(atlas.dispose);
    TerminalGlyph? last;
    var from = 0;
    do {
      atlas.beginFrame();
      for (final text in ideographs(64, from: from)) {
        last = atlas.glyph(text, TerminalRunFlags.wide);
        if (last == null) {
          break;
        }
      }
      from += 64;
    } while (last != null);
    expect(atlas.pages.length, TerminalGlyphAtlas.maxPages);
    atlas.reset();
    expect(atlas.pages, isEmpty);
  });

  /// What [screen] paints at [ratio] in [size], with [atlas].
  Future<ui.Image> paint(
    TerminalScreen screen,
    TerminalGlyphAtlas atlas,
    TerminalPalette palette, {
    required Size size,
    required double ratio,
  }) {
    final recorder = ui.PictureRecorder();
    TerminalPainter(
      screen: screen,
      metrics: atlas.metrics,
      atlas: atlas,
      palette: palette,
      focused: true,
      link: null,
      repaint: ChangeNotifier(),
    ).paint(Canvas(recorder)..scale(ratio), size);
    final picture = recorder.endRecording();
    addTearDown(picture.dispose);
    return picture.toImage(
      (size.width * ratio).round(),
      (size.height * ratio).round(),
    );
  }

  test('a screen of drawn shapes, glyphs and marks paints', () async {
    final atlas = TerminalGlyphAtlas(metrics: metrics, devicePixelRatio: 2);
    addTearDown(atlas.dispose);
    final screen = TerminalScreen()
      ..apply(
        encodeTerminalUpdate(
          rows: 2,
          cursorColumn: 6,
          lines: [
            [
              0,
              [
                for (final (column, text) in const [
                  (0, '╭'),
                  (1, '─'),
                  (2, '┬'),
                  (3, '╮'),
                  (4, '▅'),
                  (5, '\ue0b0'),
                ])
                  [column, text, 0xffffff, -1, 0],
                [6, 'e\u0301', 0xffffff, -1, 0],
                [7, 'ab', 0xffffff, 0x000000, TerminalRunFlags.underline],
                [9, '😀', 0xffffff, -1, TerminalRunFlags.wide],
              ],
            ],
          ],
        ),
      );
    final image = await paint(
      screen,
      atlas,
      TerminalPalette.of(const ColorScheme.dark()),
      size: const Size(200, 60),
      ratio: 2,
    );
    image.dispose();
    // The corners, the arrow and the glyphs are in the atlas; the lines and
    // the block are not.
    expect(atlas.pages.single, isNotNull);
  });

  test('a shape from the atlas stays in its cell', () async {
    // A cell 8.4 pixels wide at a ratio of 1.25: 10 or 11 device pixels wide
    // depending on the column (the third is 10), its rows 21 or 22.
    final metrics = TerminalMetrics(
      font: TerminalFont(family: 'monospace', fallback: const []),
      fontSize: 14,
      cellWidth: 8.4,
      cellHeight: 17,
    );
    const ratio = 1.25;
    final atlas = TerminalGlyphAtlas(metrics: metrics, devicePixelRatio: ratio);
    addTearDown(atlas.dispose);
    final palette = TerminalPalette.of(const ColorScheme.dark());
    final screen = TerminalScreen()
      ..apply(
        encodeTerminalUpdate(
          columns: 6,
          cursorShape: TerminalCursorShape.hidden,
          lines: [
            [
              0,
              [
                [2, '╭', 0xffffff, -1, 0],
              ],
            ],
            [
              1,
              [
                [2, '\ue0b0', 0xffffff, -1, 0],
              ],
            ],
          ],
        ),
      );
    final image = await paint(
      screen,
      atlas,
      palette,
      size: const Size(70, 70),
      ratio: ratio,
    );
    addTearDown(image.dispose);
    final pixels = (await image.toByteData())!;
    int device(double logical) => (logical * ratio).round();
    final column3 = device(6 + 3 * 8.4);
    final row2 = device(6 + 2 * 17.0);
    final background = palette.background.toARGB32();
    bool painted(int x, int y) {
      final offset = (y * image.width + x) * 4;
      final argb =
          pixels.getUint8(offset + 3) << 24 |
          pixels.getUint8(offset) << 16 |
          pixels.getUint8(offset + 1) << 8 |
          pixels.getUint8(offset + 2);
      return argb != background;
    }

    // The shapes reach the cell's right edge: the corner's arm, the arrow's
    // tip.
    expect(painted(column3 - 1, device(6 + 8.5)), isTrue);
    expect(painted(column3 - 1, device(6 + 17 + 8.5)), isTrue);
    // Nothing past it: not in the next column, not in the next row.
    for (var y = 0; y < row2; y++) {
      expect(painted(column3, y), isFalse, reason: 'column 3, y $y');
    }
    for (var x = device(6 + 2 * 8.4); x < column3; x++) {
      expect(painted(x, row2), isFalse, reason: 'row 2, x $x');
    }
  });

  test('a cell is whole device pixels wide, the advance rounded up', () {
    final font = TerminalFont(family: 'monospace', fallback: const []);
    // The test font's advance is its size.
    for (final (fontSize, ratio, pixels) in [
      (14.0, 1.0, 14.0),
      (13.3, 1.0, 14.0),
      (13.3, 1.5, 20.0),
    ]) {
      final measured = TerminalMetrics.measure(
        font: font,
        fontSize: fontSize,
        devicePixelRatio: ratio,
      );
      expect(measured.cellWidth * ratio, pixels);
    }
  });
}
