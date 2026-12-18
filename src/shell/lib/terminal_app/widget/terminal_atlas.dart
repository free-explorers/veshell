import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';
import 'package:shell/terminal_app/widget/terminal_painter.dart';

/// Where a glyph is in a [TerminalGlyphAtlas]: its [page] and its [rect] in
/// that page's texture.
@immutable
class TerminalGlyph {
  const TerminalGlyph(this.page, this.rect, {required this.color});

  final int page;
  final Rect rect;

  /// Drawn in its font's own colors (an emoji): the painter leaves it
  /// untinted.
  final bool color;
}

/// The glyphs a terminal has shown, rasterized once into textures at the
/// screen's pixel ratio: a frame draws them all from them in one call a
/// texture, instead of laying text out.
///
/// Glyphs are white, for the painter to tint; color glyphs (emoji) keep their
/// colors. Each slot holds its glyph's cells and one more, for the icons that
/// overhang their cell. The characters drawn to the cell that are not
/// rectangles (rounded corners, powerline arrows, see [isAtlasShape]) are
/// rasterized here too, anti-aliased, each in a slot of exactly the cell it
/// is drawn in ([shape]).
///
/// The textures are pages of a fixed size, filled one after the other: a
/// frame that brings new glyphs redraws the pages they go to only, never the
/// glyphs of the full pages before them.
///
/// A frame rasterizes [newGlyphsPerFrame] new glyphs at most: the terminal
/// shares the shell's UI thread, and a screen of glyphs never seen (a CJK
/// text scrolling by) would hold every animation of the shell for tens of
/// milliseconds. The others are [deferred] to the next frames, which it asks
/// for: listen to repaint.
class TerminalGlyphAtlas extends ChangeNotifier {
  TerminalGlyphAtlas({required this.metrics, required this.devicePixelRatio})
    : cellWidth = wholeDevicePixels(metrics.cellWidth * devicePixelRatio),
      cellHeight = wholeDevicePixels(metrics.cellHeight * devicePixelRatio);

  /// The pages' width.
  static const int width = 2048;

  /// The pages' height, before rounding down to whole lines of glyphs.
  static const int _pageHeight = 512;

  /// The pages the atlas stops growing at: then it is rebuilt with the
  /// glyphs in use only.
  static const int maxPages = 8;

  /// The new glyphs a frame rasterizes, about 5 ms of text layout.
  static const int newGlyphsPerFrame = 256;

  /// The slot of a glyph left for a later frame: not drawn in this one.
  static const deferred = TerminalGlyph(-1, Rect.zero, color: false);

  /// The run flags a glyph's look depends on.
  static const int _styleFlags =
      TerminalRunFlags.bold | TerminalRunFlags.italic | TerminalRunFlags.wide;

  final TerminalMetrics metrics;
  final double devicePixelRatio;

  /// A cell, in the textures' pixels.
  final int cellWidth;
  final int cellHeight;

  /// The pages' height: whole lines of glyphs.
  late final int pageHeight = math.max(
    cellHeight,
    _pageHeight - _pageHeight % math.max(1, cellHeight),
  );

  /// The glyphs: a character by an int (its rune and style), longer text
  /// (combining marks, emoji sequences) by a string, a shape by its rune and
  /// size.
  final _glyphs = <Object, TerminalGlyph>{};

  /// The ASCII glyphs, by style ([_styleIndex]) and code unit: the common
  /// case, looked up in a list.
  final _asciiGlyphs = List<List<TerminalGlyph?>>.generate(
    8,
    (_) => List<TerminalGlyph?>.filled(128, null),
  );

  /// The glyphs to draw at the next [flush].
  final _pending = <_Pending>[];
  final _pages = <_Page>[];
  int _newThisFrame = 0;
  bool _deferredThisFrame = false;
  bool _disposed = false;
  int _shelfTop = 0;
  int _shelfX = 0;

  /// The textures of the pages, by index; a page's is null until a glyph
  /// was [flush]ed into it.
  Iterable<ui.Image?> get pages => _pages.map((page) => page.image);

  /// The glyph of [text] in the style of [flags] (bold, italic, wide), queued
  /// to be drawn at the next [flush] when new; none when the atlas is full.
  TerminalGlyph? glyph(String text, int flags) {
    final style = flags & _styleFlags;
    final rune = _singleRune(text);
    final key = rune < 0 ? '$style|$text' : rune << 5 | style;
    return _glyphs[key] ??
        _remember(
          key,
          _allocate(
            (text: text, rune: rune, style: style),
            width: (style & TerminalRunFlags.wide != 0 ? 3 : 2) * cellWidth,
            color: isColorGlyph(text),
          ),
        );
  }

  /// The glyph of the ASCII character [unit] in the style of [flags], as
  /// [glyph] gives it.
  TerminalGlyph? ascii(int unit, int flags) {
    final glyphs = _asciiGlyphs[_styleIndex(flags)];
    return glyphs[unit] ??
        _cacheable(glyph(String.fromCharCode(unit), flags), (known) {
          glyphs[unit] = known;
        });
  }

  /// The glyph of the narrow character [unit] (one UTF-16 unit) in the style
  /// of [flags], as [glyph] gives it, found without building its text.
  TerminalGlyph? unit(int unit, int flags) =>
      _glyphs[unit << 5 | flags & _styleFlags] ??
      glyph(String.fromCharCode(unit), flags);

  /// The shape of [rune] ([isAtlasShape]) in a cell of [width] by [height]
  /// texture pixels, the cell it is drawn in: one a size the cells come in.
  TerminalGlyph? shape(int rune, int width, int height) {
    final clamped = math.min(height, cellHeight);
    final key = (rune, width, clamped);
    return _glyphs[key] ??
        _remember(
          key,
          _allocate(
            (text: null, rune: rune, style: 0),
            width: width,
            height: clamped,
            color: false,
          ),
        );
  }

  TerminalGlyph? _remember(Object key, TerminalGlyph? found) =>
      _cacheable(found, (known) => _glyphs[key] = known);

  /// [found], passed to [remember] when it is a glyph to keep: not missing
  /// (a full atlas), not [deferred].
  static TerminalGlyph? _cacheable(
    TerminalGlyph? found,
    void Function(TerminalGlyph) remember,
  ) {
    if (found != null && !identical(found, deferred)) {
      remember(found);
    }
    return found;
  }

  static int _styleIndex(int flags) =>
      (flags & TerminalRunFlags.bold != 0 ? 1 : 0) |
      (flags & TerminalRunFlags.italic != 0 ? 2 : 0) |
      (flags & TerminalRunFlags.wide != 0 ? 4 : 0);

  /// The character [text] is when it is one, else -1.
  static int _singleRune(String text) {
    if (text.length == 1) {
      return text.codeUnitAt(0);
    }
    if (text.length == 2) {
      final high = text.codeUnitAt(0);
      final low = text.codeUnitAt(1);
      if (high >= 0xD800 && high < 0xDC00 && low >= 0xDC00 && low < 0xE000) {
        return 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00);
      }
    }
    return -1;
  }

  /// A slot of [width] by [height] (a line of glyphs by default) for
  /// [source], queued to be drawn.
  TerminalGlyph? _allocate(
    _Source source, {
    required int width,
    required bool color,
    int? height,
  }) {
    if (_newThisFrame >= newGlyphsPerFrame) {
      _deferredThisFrame = true;
      return deferred;
    }
    if (_pages.isNotEmpty && _shelfX + width > TerminalGlyphAtlas.width) {
      _shelfTop += cellHeight;
      _shelfX = 0;
    }
    if (_pages.isEmpty || _shelfTop + cellHeight > pageHeight) {
      if (_pages.length == maxPages) {
        return null;
      }
      _pages.add(_Page());
      _shelfTop = 0;
      _shelfX = 0;
    }
    _pages.last.height = _shelfTop + cellHeight;
    final glyph = TerminalGlyph(
      _pages.length - 1,
      Rect.fromLTWH(
        _shelfX.toDouble(),
        _shelfTop.toDouble(),
        width.toDouble(),
        (height ?? cellHeight).toDouble(),
      ),
      color: color,
    );
    _shelfX += width;
    _newThisFrame++;
    _pending.add((
      text: source.text,
      rune: source.rune,
      style: source.style,
      glyph: glyph,
    ));
    return glyph;
  }

  /// Starts a frame's count of new glyphs.
  void beginFrame() {
    _newThisFrame = 0;
    _deferredThisFrame = false;
  }

  /// Ends a frame: one that deferred glyphs asks for another, for them.
  void endFrame() {
    if (!_deferredThisFrame) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed) {
        notifyListeners();
      }
    });
  }

  /// Forgets every glyph, to start over in an empty atlas.
  void reset() {
    _newThisFrame = 0;
    for (final glyphs in _asciiGlyphs) {
      glyphs.fillRange(0, glyphs.length, null);
    }
    _glyphs.clear();
    _pending.clear();
    for (final page in _pages) {
      page.image?.dispose();
    }
    _pages.clear();
    _shelfTop = 0;
    _shelfX = 0;
  }

  /// Draws the new glyphs into their pages, on the GPU: a page's old texture
  /// and its new glyphs become its new texture. Pages fill in order: the new
  /// glyphs are on the first pending one's page and the ones after it.
  void flush() {
    if (_pending.isEmpty) {
      return;
    }
    for (
      var index = _pending.first.glyph.page;
      index < _pages.length;
      index++
    ) {
      final page = _pages[index];
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final old = page.image;
      if (old != null) {
        canvas.drawImage(old, Offset.zero, Paint()..blendMode = BlendMode.src);
      }
      for (final pending in _pending) {
        if (pending.glyph.page == index) {
          _draw(canvas, pending);
        }
      }
      final picture = recorder.endRecording();
      page.image = picture.toImageSync(width, page.height);
      picture.dispose();
      old?.dispose();
    }
    _pending.clear();
  }

  void _draw(Canvas canvas, _Pending pending) {
    final slot = pending.glyph.rect;
    canvas
      ..save()
      ..clipRect(slot);
    final text = pending.text;
    if (text == null) {
      canvas
        ..translate(slot.left, slot.top)
        ..scale(devicePixelRatio);
      paintAtlasShape(
        canvas,
        pending.rune,
        metrics,
        slot.size / devicePixelRatio,
        devicePixelRatio,
      );
    } else {
      final paragraph = _layout(text, pending.style, pending.glyph.color);
      canvas.drawParagraph(
        paragraph,
        Offset(slot.left, slot.top + (cellHeight - paragraph.height) / 2),
      );
      paragraph.dispose();
    }
    canvas.restore();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final page in _pages) {
      page.image?.dispose();
    }
    _pages.clear();
    super.dispose();
  }

  ui.Paragraph _layout(String text, int style, bool color) {
    final fontSize = metrics.fontSize * devicePixelRatio;
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              fontFamily: metrics.font.family,
              fontSize: fontSize,
              maxLines: 1,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: const Color(0xFFFFFFFF),
              fontFamily: metrics.font.family,
              fontFamilyFallback: metrics.font.fallback.isEmpty
                  ? null
                  : metrics.font.fallbackFor(text, color: color),
              fontSize: fontSize,
              fontWeight: style & TerminalRunFlags.bold != 0
                  ? FontWeight.bold
                  : FontWeight.normal,
              fontStyle: style & TerminalRunFlags.italic != 0
                  ? FontStyle.italic
                  : FontStyle.normal,
            ),
          )
          ..addText(text);
    return builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
  }
}

/// What a glyph is drawn from: some text in a style, or (no text) the
/// shape [isAtlasShape] of a rune.
typedef _Source = ({String? text, int rune, int style});

/// A glyph to draw at the next flush, from its source.
typedef _Pending = ({String? text, int rune, int style, TerminalGlyph glyph});

/// A texture of the atlas, and the height its glyphs reach.
class _Page {
  ui.Image? image;
  int height = 0;
}

/// Whether [text] is drawn in its font's own colors (an emoji), which the
/// painter then leaves untinted.
bool isColorGlyph(String text) {
  for (final rune in text.runes) {
    if (rune == 0xFE0F ||
        (rune >= 0x1F000 && rune <= 0x1FAFF) ||
        (rune >= 0x1F1E6 && rune <= 0x1F1FF)) {
      return true;
    }
  }
  return false;
}
