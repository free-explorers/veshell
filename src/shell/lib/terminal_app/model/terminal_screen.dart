import 'dart:convert';
import 'dart:typed_data';

/// The style bits of a [TerminalRun], as the compositor sends them.
abstract final class TerminalRunFlags {
  static const int bold = 1;
  static const int italic = 1 << 1;
  static const int underline = 1 << 2;
  static const int strikeout = 1 << 3;

  /// One character two columns wide.
  static const int wide = 1 << 4;
  static const int doubleUnderline = 1 << 5;
  static const int undercurl = 1 << 6;

  /// Part of the selection, or of the search match.
  static const int selected = 1 << 7;

  /// A run of one character placed on its own: wide, beyond the BMP (two
  /// UTF-16 units), or with combining marks. The others are one UTF-16 unit
  /// a column.
  static const int single = 1 << 8;
}

/// Some text of one style, from [column] of its line.
///
/// A run is either text of one UTF-16 unit a column (ASCII, box drawing,
/// accented letters), or a single character the painter places on its own
/// ([single]): wide, beyond the BMP, or with combining marks.
class TerminalRun {
  TerminalRun({
    required this.column,
    required this.text,
    required this.foreground,
    required this.background,
    required this.flags,
  });

  final int column;
  final String text;

  /// `0xRRGGBB`.
  final int foreground;

  /// `0xRRGGBB`, or `-1` for the terminal's background.
  final int background;
  final int flags;

  bool has(int flag) => flags & flag != 0;

  /// A single character the painter places on its own, as the compositor
  /// decided ([TerminalRunFlags.single]).
  bool get single => flags & TerminalRunFlags.single != 0;

  /// The columns the run covers: the painter asks on every frame.
  late final int width = has(TerminalRunFlags.wide)
      ? 2
      : single
      ? 1
      : text.length;
}

/// Reads an update's little-endian values in turn.
class _Reader {
  _Reader(this._data);

  final ByteData _data;
  int offset = 0;

  /// The text's UTF-16 units, reused from run to run.
  static var _units = Uint16List(256);

  int uint8() => _data.getUint8(offset++);

  int uint16() {
    final value = _data.getUint16(offset, Endian.little);
    offset += 2;
    return value;
  }

  int uint32() {
    final value = _data.getUint32(offset, Endian.little);
    offset += 4;
    return value;
  }

  int int32() {
    final value = _data.getInt32(offset, Endian.little);
    offset += 4;
    return value;
  }

  /// A count of UTF-16 units, then the units.
  String text() {
    final length = uint16();
    if (length > _units.length) {
      _units = Uint16List(length);
    }
    final units = _units;
    for (var index = 0; index < length; index++) {
      units[index] = _data.getUint16(offset, Endian.little);
      offset += 2;
    }
    return String.fromCharCodes(units, 0, length);
  }
}

/// How the cursor is drawn.
enum TerminalCursorShape { block, underline, beam, hollow, hidden }

/// What the compositor last sent of a terminal's screen.
class TerminalScreen {
  int columns = 0;
  int rows = 0;

  /// Each line of the view, top first.
  List<List<TerminalRun>> lines = const [];
  int cursorRow = 0;
  int cursorColumn = 0;
  TerminalCursorShape cursorShape = TerminalCursorShape.block;

  /// How many lines the view is scrolled back, out of [historySize].
  int displayOffset = 0;
  int historySize = 0;

  /// The application asked for the mouse.
  bool mouse = false;

  /// An application holds the alternate screen (an editor, a pager).
  bool altScreen = false;
  bool hasSelection = false;

  /// The tile an update from the compositor is for: the id it starts with.
  static String updateId(ByteData message) =>
      utf8.decode(Uint8List.sublistView(message, 1, 1 + message.getUint8(0)));

  /// Applies an update from the compositor: the lines it lists change.
  ///
  /// Its layout, little-endian, is the compositor's (`UpdateHeader` and
  /// `RowEncoder` in `terminal/render.rs`): the id ([updateId]), the columns and rows, the
  /// cursor, the display offset and history size, the state bits, then the
  /// changed lines, each its row and its runs.
  void apply(ByteData message) {
    final reader = _Reader(message)..offset = 1 + message.getUint8(0);
    final newColumns = reader.uint16();
    final newRows = reader.uint16();
    if (newRows != rows || newColumns != columns || lines.length != newRows) {
      final resized = List<List<TerminalRun>>.generate(
        newRows,
        (index) => index < lines.length ? lines[index] : const [],
      );
      lines = resized;
      rows = newRows;
      columns = newColumns;
    }
    cursorRow = reader.int32();
    cursorColumn = reader.uint16();
    final shape = reader.uint8();
    cursorShape = shape < TerminalCursorShape.values.length
        ? TerminalCursorShape.values[shape]
        : TerminalCursorShape.block;
    displayOffset = reader.uint32();
    historySize = reader.uint32();
    final bits = reader.uint8();
    mouse = bits & 1 != 0;
    altScreen = bits & 2 != 0;
    hasSelection = bits & 4 != 0;
    final lineCount = reader.uint16();
    for (var line = 0; line < lineCount; line++) {
      final row = reader.uint16();
      final runCount = reader.uint16();
      final runs = List<TerminalRun>.generate(
        runCount,
        (_) => TerminalRun(
          column: reader.uint16(),
          foreground: reader.uint32(),
          background: reader.int32(),
          flags: reader.uint16(),
          text: reader.text(),
        ),
        growable: false,
      );
      if (row < rows) {
        lines[row] = runs;
      }
    }
  }

  /// The text of [row], one UTF-16 unit a column so that an index is a
  /// column: wide characters are followed by a space, and a character that
  /// takes more than one unit is replaced. For the links under the pointer.
  String lineText(int row) {
    if (row < 0 || row >= lines.length) {
      return '';
    }
    final buffer = List<String>.filled(columns, ' ');
    for (final run in lines[row]) {
      if (run.single) {
        if (run.column < columns) {
          buffer[run.column] = run.text.length == 1 ? run.text : '�';
        }
        continue;
      }
      for (var index = 0; index < run.text.length; index++) {
        final column = run.column + index;
        if (column < columns) {
          buffer[column] = run.text[index];
        }
      }
    }
    return buffer.join();
  }

  /// The character the cursor is on, if any.
  TerminalRun? runAt(int row, int column) {
    if (row < 0 || row >= lines.length) {
      return null;
    }
    for (final run in lines[row]) {
      if (column >= run.column && column < run.column + run.width) {
        return run;
      }
    }
    return null;
  }

  void clear() {
    lines = List.generate(rows, (_) => const []);
    hasSelection = false;
  }
}

/// A link found in a line of text: its columns and its target.
class TerminalLink {
  const TerminalLink({
    required this.row,
    required this.start,
    required this.end,
    required this.uri,
  });

  final int row;

  /// The first column, and the one after the last.
  final int start;
  final int end;
  final String uri;
}

final _linkPattern = RegExp(
  r'''(?:https?|ftp|file)://[^\s<>"'`{}|\\^]+|mailto:[^\s<>"'`]+''',
);

/// The link of [text] (the line [row]) under [column], if any. Closing
/// punctuation at its end is the sentence's, not the link's.
TerminalLink? linkAt(String text, int row, int column) {
  for (final match in _linkPattern.allMatches(text)) {
    var end = match.end;
    while (end > match.start &&
        '.,;:!?)]\'"'.contains(text[end - 1]) &&
        !(text[end - 1] == ')' &&
            text.substring(match.start, end).contains('('))) {
      end--;
    }
    if (column >= match.start && column < end) {
      return TerminalLink(
        row: row,
        start: match.start,
        end: end,
        uri: text.substring(match.start, end),
      );
    }
  }
  return null;
}
