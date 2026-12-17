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
}

/// Some text of one style, from [column] of its line.
///
/// A run is either ASCII text, one character a column, or a single character
/// (wide, or not ASCII) the painter places on its own: monospace fonts and
/// their fallbacks disagree on the width of the others.
class TerminalRun {
  TerminalRun({
    required this.column,
    required this.text,
    required this.foreground,
    required this.background,
    required this.flags,
  });

  /// `[column, text, foreground, background, flags]`, the background `-1`
  /// where it is the terminal's own.
  factory TerminalRun.fromJson(List<dynamic> json) => TerminalRun(
    column: json[0] as int,
    text: json[1] as String,
    foreground: json[2] as int,
    background: json[3] as int,
    flags: json[4] as int,
  );

  final int column;
  final String text;

  /// `0xRRGGBB`.
  final int foreground;

  /// `0xRRGGBB`, or `-1` for the terminal's background.
  final int background;
  final int flags;

  bool has(int flag) => flags & flag != 0;

  /// The columns the run covers: the painter asks on every frame.
  late final int width = has(TerminalRunFlags.wide) ? 2 : _singleOrText;

  int get _singleOrText {
    final runes = text.runes;
    if (runes.isEmpty) {
      return 0;
    }
    // A single non-ASCII character (with its combining marks) is one cell.
    return runes.first > 0x7f ? 1 : text.length;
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

  /// Applies an `update` from the compositor: the lines it lists change.
  void apply(Map<String, dynamic> update) {
    final newColumns = update['columns'] as int;
    final newRows = update['rows'] as int;
    if (newRows != rows || newColumns != columns || lines.length != newRows) {
      final resized = List<List<TerminalRun>>.generate(
        newRows,
        (index) => index < lines.length ? lines[index] : const [],
      );
      lines = resized;
      rows = newRows;
      columns = newColumns;
    }
    for (final entry in update['lines'] as List<dynamic>) {
      final pair = entry as List<dynamic>;
      final row = pair[0] as int;
      if (row < 0 || row >= rows) {
        continue;
      }
      lines[row] = [
        for (final run in pair[1] as List<dynamic>)
          TerminalRun.fromJson(run as List<dynamic>),
      ];
    }
    final cursor = update['cursor'] as Map<String, dynamic>;
    cursorRow = cursor['row'] as int;
    cursorColumn = cursor['column'] as int;
    cursorShape =
        TerminalCursorShape.values.asNameMap()[cursor['shape']] ??
        TerminalCursorShape.block;
    displayOffset = update['displayOffset'] as int;
    historySize = update['historySize'] as int;
    mouse = update['mouse'] as bool;
    altScreen = update['altScreen'] as bool;
    hasSelection = update['selection'] as bool;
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
      if (run.has(TerminalRunFlags.wide) || run.text.runes.first > 0x7f) {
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
