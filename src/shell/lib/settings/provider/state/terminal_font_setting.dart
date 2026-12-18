import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';

part 'terminal_font_setting.g.dart';

const terminalFontFamilyPath = 'terminal.fontFamily';
const terminalFontSizePath = 'terminal.fontSize';

/// The size the terminal's text has when the setting is missing or unusable.
const defaultTerminalFontSize = 15.0;

/// The sizes the terminal's text can have: smaller is unreadable, larger
/// leaves a tile only a few columns.
const minTerminalFontSize = 6.0;
const maxTerminalFontSize = 72.0;

/// The family the terminal's text is set in: empty for fontconfig's
/// `monospace`.
@Riverpod(keepAlive: true)
String terminalFontFamilySetting(Ref ref) {
  final value = ref.watch(jsonValueByPathProvider(terminalFontFamilyPath));
  return value is String ? value.trim() : '';
}

/// The size of the terminal's text, in logical pixels.
@Riverpod(keepAlive: true)
double terminalFontSizeSetting(Ref ref) {
  final value = ref.watch(jsonValueByPathProvider(terminalFontSizePath));
  return value is num && value.isFinite
      ? value.toDouble().clamp(minTerminalFontSize, maxTerminalFontSize)
      : defaultTerminalFontSize;
}
