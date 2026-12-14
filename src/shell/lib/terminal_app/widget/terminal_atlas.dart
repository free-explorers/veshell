import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';
import 'package:shell/terminal_app/widget/terminal_painter.dart';

/// The glyphs a terminal has shown, rasterized once into a texture at the
/// screen's pixel ratio: a frame draws them all from it in one call, instead
/// of laying text out.
///
/// Glyphs are white, for the painter to tint; color glyphs (emoji) keep their
/// colors. Each slot holds its glyph's cells and one more, for the icons that
/// overhang their cell.
///
/// A frame rasterizes [newGlyphsPerFrame] new glyphs at most: the terminal
/// shares the shell's UI thread, and a screen of glyphs never seen (a CJK
/// text scrolling by) would hold every animation of the shell for tens of
/// milliseconds. The others are [deferred] to the next frames, which it asks
/// for: listen to repaint.
class TerminalGlyphAtlas extends ChangeNotifier {
  TerminalGlyphAtlas({required this.metrics, required this.devicePixelRatio})
    : cellWidth = (metrics.cellWidth * devicePixelRatio).ceil(),
      cellHeight = (metrics.cellHeight * devicePixelRatio).ceil();

  /// The texture's width, and the height it stops growing at (then it is
  /// rebuilt with the glyphs in use only).
  static const int width = 2048;
  static const int maxHeight = 4096;

  /// The new glyphs a frame rasterizes, about 5 ms of text layout.
  static const int newGlyphsPerFrame = 256;

  /// The slot of a glyph left for a later frame: not drawn in this one.
  static const Rect deferred = Rect.fromLTRB(-1, -1, -1, -1);

  final TerminalMetrics metrics;
  final double devicePixelRatio;

  /// A cell, in the texture's pixels.
  final int cellWidth;
  final int cellHeight;

  final _slots = <String, Rect>{};

  /// The ASCII glyphs' slots, by style ([_styleIndex]) and code unit: the
  /// common case, looked up without building a key.
  final _asciiSlots = List<List<Rect?>>.generate(
    8,
    (_) => List<Rect?>.filled(128, null),
  );
  final _pending = <({String text, int style, Rect slot})>[];
  int _newThisFrame = 0;
  bool _deferredThisFrame = false;
  bool _disposed = false;
  int _shelfTop = 0;
  int _shelfX = 0;
  ui.Image? _image;

  /// The texture, once a glyph was [flush]ed into it.
  ui.Image? get image => _image;

  /// The slot of [text] in the style of [flags] (bold, italic, wide), queued
  /// to be drawn at the next [flush] when new; none when the texture is full.
  Rect? slot(String text, int flags) {
    final style =
        flags &
        (TerminalRunFlags.bold |
            TerminalRunFlags.italic |
            TerminalRunFlags.wide);
    final key = '$style|$text';
    final known = _slots[key];
    if (known != null) {
      return known;
    }
    if (_newThisFrame >= newGlyphsPerFrame) {
      _deferredThisFrame = true;
      return deferred;
    }
    final cells = style & TerminalRunFlags.wide != 0 ? 2 : 1;
    final slotWidth = (cells + 1) * cellWidth;
    if (_shelfX + slotWidth > width) {
      _shelfTop += cellHeight;
      _shelfX = 0;
    }
    if (_shelfTop + cellHeight > maxHeight) {
      return null;
    }
    final slot = Rect.fromLTWH(
      _shelfX.toDouble(),
      _shelfTop.toDouble(),
      slotWidth.toDouble(),
      cellHeight.toDouble(),
    );
    _shelfX += slotWidth;
    _newThisFrame++;
    _slots[key] = slot;
    _pending.add((text: text, style: style, slot: slot));
    return slot;
  }

  /// The slot of the ASCII character [unit] in the style of [flags], as
  /// [slot] gives it.
  Rect? asciiSlot(int unit, int flags) {
    final slots = _asciiSlots[_styleIndex(flags)];
    final known = slots[unit];
    if (known != null) {
      return known;
    }
    final found = slot(String.fromCharCode(unit), flags);
    if (found != null && !identical(found, deferred)) {
      slots[unit] = found;
    }
    return found;
  }

  static int _styleIndex(int flags) =>
      (flags & TerminalRunFlags.bold != 0 ? 1 : 0) |
      (flags & TerminalRunFlags.italic != 0 ? 2 : 0) |
      (flags & TerminalRunFlags.wide != 0 ? 4 : 0);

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

  /// Forgets every glyph, to start over in a full texture.
  void reset() {
    _newThisFrame = 0;
    for (final slots in _asciiSlots) {
      slots.fillRange(0, slots.length, null);
    }
    _slots.clear();
    _pending.clear();
    _shelfTop = 0;
    _shelfX = 0;
    _image?.dispose();
    _image = null;
  }

  /// Draws the new glyphs into the texture, on the GPU: the old texture and
  /// the new glyphs become the new one.
  void flush() {
    if (_pending.isEmpty) {
      return;
    }
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final old = _image;
    if (old != null) {
      canvas.drawImage(old, Offset.zero, Paint()..blendMode = BlendMode.src);
    }
    for (final glyph in _pending) {
      final paragraph = _layout(glyph.text, glyph.style);
      canvas
        ..save()
        ..clipRect(glyph.slot)
        ..drawParagraph(
          paragraph,
          Offset(
            glyph.slot.left,
            glyph.slot.top + (cellHeight - paragraph.height) / 2,
          ),
        )
        ..restore();
      paragraph.dispose();
    }
    _pending.clear();
    final picture = recorder.endRecording();
    _image = picture.toImageSync(width, _shelfTop + cellHeight);
    picture.dispose();
    old?.dispose();
  }

  @override
  void dispose() {
    _disposed = true;
    _image?.dispose();
    _image = null;
    super.dispose();
  }

  ui.Paragraph _layout(String text, int style) {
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
                  : metrics.font.fallbackFor(text, color: isColorGlyph(text)),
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
