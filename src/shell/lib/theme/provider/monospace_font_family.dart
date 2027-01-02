import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'monospace_font_family.g.dart';

/// The monospace family used until fontconfig names one, or without it.
const fallbackMonospaceFontFamily = 'Noto Sans Mono';

/// The system's monospace family. The text engine matches family names only: it
/// does not resolve fontconfig's `monospace` alias, and would draw it with the
/// shell's sans serif fallbacks.
@Riverpod(keepAlive: true)
Future<String> monospaceFontFamily(Ref ref) async {
  try {
    final matched = await Process.run('fc-match', [
      '--format=%{family[0]}',
      'monospace',
    ]);
    final family = (matched.stdout as String).trim();
    if (matched.exitCode == 0 && family.isNotEmpty) return family;
  } on Object {
    // No fontconfig tools.
  }
  return fallbackMonospaceFontFamily;
}
