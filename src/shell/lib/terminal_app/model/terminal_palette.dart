import 'package:material_ui/material_ui.dart';

/// The colors a terminal is drawn in, from the shell's theme: its text, its
/// background, the cursor, the selection and the 16 ANSI colors, which the
/// compositor resolves the cells' colors with.
@immutable
class TerminalPalette {
  const TerminalPalette({
    required this.foreground,
    required this.background,
    required this.cursor,
    required this.selection,
    required this.selectionText,
    required this.ansi,
  });

  /// The palette of [scheme]: the surface's colors, and ANSI colors tuned to
  /// read on it.
  factory TerminalPalette.of(ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    return TerminalPalette(
      foreground: scheme.onSurface,
      background: scheme.surfaceContainerLowest,
      cursor: scheme.primary,
      selection: scheme.primaryContainer,
      selectionText: scheme.onPrimaryContainer,
      ansi: dark ? _darkAnsi : _lightAnsi,
    );
  }

  final Color foreground;
  final Color background;
  final Color cursor;
  final Color selection;
  final Color selectionText;

  /// Black, red, green, yellow, blue, magenta, cyan and white, then their
  /// bright versions.
  final List<Color> ansi;

  static const _darkAnsi = [
    Color(0xFF45475A),
    Color(0xFFF38BA8),
    Color(0xFFA6E3A1),
    Color(0xFFF9E2AF),
    Color(0xFF89B4FA),
    Color(0xFFF5C2E7),
    Color(0xFF94E2D5),
    Color(0xFFBAC2DE),
    Color(0xFF585B70),
    Color(0xFFF7A8BE),
    Color(0xFFBDEBB9),
    Color(0xFFFBEAC3),
    Color(0xFFA8C8FB),
    Color(0xFFF8D4EE),
    Color(0xFFB0EAE0),
    Color(0xFFDDE2F0),
  ];

  static const _lightAnsi = [
    Color(0xFF5C5F77),
    Color(0xFFD20F39),
    Color(0xFF40A02B),
    Color(0xFFB7791F),
    Color(0xFF1E66F5),
    Color(0xFFB4359C),
    Color(0xFF13858C),
    Color(0xFFACB0BE),
    Color(0xFF6C6F85),
    Color(0xFFE64553),
    Color(0xFF2E7D32),
    Color(0xFFDF8E1D),
    Color(0xFF3B7DD8),
    Color(0xFF8839EF),
    Color(0xFF179299),
    Color(0xFFBCC0CC),
  ];

  static int _rgb(Color color) => color.toARGB32() & 0xFFFFFF;

  /// The palette as the compositor reads it.
  Map<String, Object> toJson() => {
    'foreground': _rgb(foreground),
    'background': _rgb(background),
    'cursor': _rgb(cursor),
    'selection': _rgb(selection),
    'selectionText': _rgb(selectionText),
    'ansi': [for (final color in ansi) _rgb(color)],
  };

  @override
  bool operator ==(Object other) =>
      other is TerminalPalette &&
      other.foreground == foreground &&
      other.background == background &&
      other.cursor == cursor &&
      other.selection == selection &&
      other.selectionText == selectionText &&
      identical(other.ansi, ansi);

  @override
  int get hashCode => Object.hash(
    foreground,
    background,
    cursor,
    selection,
    selectionText,
    identityHashCode(ansi),
  );
}
