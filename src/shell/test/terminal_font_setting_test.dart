import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/settings/provider/installed_monospace_fonts.dart';
import 'package:shell/settings/provider/state/terminal_font_setting.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';
import 'package:shell/terminal_app/provider/terminal_font.dart';

void main() {
  ProviderContainer containerWith(String path, Object? stored) {
    final container = ProviderContainer(
      overrides: [jsonValueByPathProvider(path).overrideWithValue(stored)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('the font size is the stored one, kept to a readable range', () {
    for (final (stored, size) in [
      (15, 15.0),
      (12.5, 12.5),
      (1, minTerminalFontSize),
      (500, maxTerminalFontSize),
      (null, defaultTerminalFontSize),
      ('large', defaultTerminalFontSize),
      (double.nan, defaultTerminalFontSize),
    ]) {
      final container = containerWith(terminalFontSizePath, stored);
      expect(
        container.read(terminalFontSizeSettingProvider),
        size,
        reason: '$stored',
      );
    }
  });

  test('the font family is the stored one, empty for the system font', () {
    for (final (stored, family) in [
      (' Hack ', 'Hack'),
      ('', ''),
      (null, ''),
      (14, ''),
    ]) {
      final container = containerWith(terminalFontFamilyPath, stored);
      expect(
        container.read(terminalFontFamilySettingProvider),
        family,
        reason: '$stored',
      );
    }
  });

  test('the listed families are distinct and sorted', () {
    expect(
      parseFontFamilies('Noto Sans Mono\nhack\n\nDejaVu Sans Mono\nhack\n'),
      ['DejaVu Sans Mono', 'hack', 'Noto Sans Mono'],
    );
  });

  test('the family is matched literally, falling back to monospace', () {
    expect(fontconfigPattern(''), 'monospace');
    expect(fontconfigPattern('Hack'), 'Hack,monospace');
    expect(
      fontconfigPattern(r'Foo-Mono:bold,x\y'),
      r'Foo\-Mono\:bold\,x\\y,monospace',
    );
  });
}
