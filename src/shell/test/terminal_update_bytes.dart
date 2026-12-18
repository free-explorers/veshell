import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';

/// An update in the compositor's layout (`UpdateHeader` and `RowEncoder` in
/// `terminal/render.rs`): [lines], each `[row, runs]`, each run `[column,
/// text, foreground, background, flags]`, [TerminalRunFlags.single] added as
/// the compositor would.
ByteData encodeTerminalUpdate({
  required List<Object> lines,
  String id = 'a',
  int columns = 20,
  int rows = 3,
  int cursorRow = 0,
  int cursorColumn = 0,
  TerminalCursorShape cursorShape = TerminalCursorShape.block,
  int displayOffset = 0,
  int historySize = 0,
  bool mouse = false,
  bool altScreen = false,
  bool selection = false,
}) {
  const little = Endian.little;
  final buffer = WriteBuffer()
    ..putUint8(utf8.encode(id).length)
    ..putUint8List(utf8.encode(id))
    ..putUint16(columns, endian: little)
    ..putUint16(rows, endian: little)
    ..putInt32(cursorRow, endian: little)
    ..putUint16(cursorColumn, endian: little)
    ..putUint8(cursorShape.index)
    ..putUint32(displayOffset, endian: little)
    ..putUint32(historySize, endian: little)
    ..putUint8((mouse ? 1 : 0) | (altScreen ? 2 : 0) | (selection ? 4 : 0))
    ..putUint16(lines.length, endian: little);
  for (final line in lines.cast<List<dynamic>>()) {
    final runs = (line[1] as List<dynamic>).cast<List<dynamic>>();
    buffer
      ..putUint16(line[0] as int, endian: little)
      ..putUint16(runs.length, endian: little);
    for (final run in runs) {
      final text = run[1] as String;
      final flags = run[4] as int;
      // Single as the compositor makes it: wide, beyond the BMP, or with
      // combining marks (the common ones, for the tests).
      final single =
          flags & TerminalRunFlags.wide != 0 ||
          text.runes.length != text.length ||
          (text.length > 1 &&
              text.codeUnitAt(1) >= 0x300 &&
              text.codeUnitAt(1) < 0x370);
      buffer
        ..putUint16(run[0] as int, endian: little)
        ..putUint32(run[2] as int, endian: little)
        ..putInt32(run[3] as int, endian: little)
        ..putUint16(
          flags | (single ? TerminalRunFlags.single : 0),
          endian: little,
        )
        ..putUint16(text.length, endian: little);
      for (final unit in text.codeUnits) {
        buffer.putUint16(unit, endian: little);
      }
    }
  }
  return buffer.done();
}
