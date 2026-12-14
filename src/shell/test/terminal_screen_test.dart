import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';
import 'package:shell/terminal_app/model/terminal_state.serializable.dart';
import 'package:shell/terminal_app/provider/terminal_font.dart';
import 'package:shell/terminal_app/terminal_application.dart';
import 'package:shell/terminal_app/widget/terminal_app.dart';

Map<String, dynamic> _update({
  required List<Object> lines,
  int columns = 20,
  int rows = 3,
}) => {
  'columns': columns,
  'rows': rows,
  'lines': lines,
  'cursor': {'row': 1, 'column': 4, 'shape': 'beam'},
  'displayOffset': 0,
  'historySize': 12,
  'mouse': false,
  'altScreen': false,
  'selection': true,
};

void main() {
  test('an update replaces the lines it lists only', () {
    final screen = TerminalScreen()
      ..apply(
        _update(
          lines: [
            [
              0,
              [
                [0, r'$ ls', 0xffffff, -1, 0],
              ],
            ],
            [
              1,
              [
                [0, 'a', 0xffffff, -1, 0],
              ],
            ],
          ],
        ),
      )
      ..apply(
        _update(
          lines: [
            [
              1,
              [
                [2, 'b', 0xff0000, 0x000000, TerminalRunFlags.bold],
              ],
            ],
          ],
        ),
      );
    expect(screen.rows, 3);
    expect(screen.lineText(0).trimRight(), r'$ ls');
    expect(screen.lineText(1).trimRight(), '  b');
    expect(screen.lines[1].single.has(TerminalRunFlags.bold), isTrue);
    expect(screen.cursorShape, TerminalCursorShape.beam);
    expect(screen.hasSelection, isTrue);
  });

  test('a wide character takes two columns of the line text', () {
    final screen = TerminalScreen()
      ..apply(
        _update(
          lines: [
            [
              0,
              [
                [0, '日', 0xffffff, -1, TerminalRunFlags.wide],
                [2, 'ab', 0xffffff, -1, 0],
              ],
            ],
          ],
        ),
      );
    expect(screen.lineText(0).substring(0, 4), '日 ab');
    expect(screen.runAt(0, 1)?.text, '日');
    expect(screen.runAt(0, 3)?.text, 'ab');
  });

  test('finds the link under a column, without trailing punctuation', () {
    const text = 'see https://example.org/a_(b). and more';
    final link = linkAt(text, 0, 10);
    expect(link?.uri, 'https://example.org/a_(b)');
    expect(link?.start, 4);
    expect(linkAt(text, 0, 2), isNull);
    expect(linkAt('(https://x.org).', 0, 3)?.uri, 'https://x.org');
  });

  test("a terminal's tile is named by its directory", () {
    expect(
      const TerminalApplication().title(
        const TerminalNativeState(cwd: '/home/me/src'),
        lookupAppLocalizations(const Locale('en')),
        home: '/home/me',
      ),
      '~/src',
    );
    expect(
      const TerminalApplication().initialState(home: '/home/me'),
      const TerminalNativeState(cwd: '/home/me'),
    );
    expect(
      nativeApplicationForAppId('veshell.terminal'),
      isA<TerminalApplication>(),
    );
  });

  test('dropped paths are quoted for the shell', () {
    expect(shellQuote('/home/me/a.txt'), '/home/me/a.txt');
    expect(shellQuote('/home/me/My File'), "'/home/me/My File'");
    expect(shellQuote("/tmp/it's"), r"'/tmp/it'\''s'");
  });

  test("fontconfig's sorted families give the font and its fallbacks", () {
    final font = TerminalFont.fromSortedFamilies(const [
      'Noto Sans Mono',
      'Hack Nerd Font Mono',
      'Noto Sans Mono',
      'Noto Color Emoji',
      '',
    ]);
    expect(font.family, 'Noto Sans Mono');
    expect(font.fallback, ['Hack Nerd Font Mono', 'Noto Color Emoji']);
    expect(
      TerminalFont.fromSortedFamilies(const []).family,
      terminalFontFallback.first,
    );
  });

  test('a glyph is laid out with the one family that draws it', () {
    final font = TerminalFont.fromSortedFamilies(
      const ['Mono', 'Icons', 'CJK'],
      coverage: {
        'Mono': FontCoverage.parse(const ['20-7e a0-17f']),
        'Icons': FontCoverage.parse(const ['e0b0-e0b3', 'f000-f2ff']),
        'CJK': FontCoverage.parse(const ['4e00-9fff 3000']),
      },
    );
    expect(font.fallbackFor('a'), isEmpty);
    expect(font.fallbackFor('\uf015'), ['Icons']);
    expect(font.fallbackFor('日'), ['CJK']);
    // Nothing known draws it: the whole list, for the engine to try.
    expect(font.fallbackFor('\u{1d11e}'), ['Icons', 'CJK']);
    expect(font.fallbackFor('😀', color: true), ['Icons', 'CJK']);
    expect(
      FontCoverage.parse(const ['20-7e', '7f-a0 3000']).contains(0xa0),
      isTrue,
    );
  });
}
