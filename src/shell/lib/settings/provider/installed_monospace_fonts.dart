import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'installed_monospace_fonts.g.dart';

/// The installed monospace families, sorted for a picker. Auto-disposed, so
/// reopening the editor lists the fonts installed during the session.
@riverpod
Future<List<String>> monospaceFontFamilies(Ref ref) async {
  try {
    final listed = await Process.run('fc-list', [
      ':spacing=mono',
      r'--format=%{family[0]}\n',
    ]);
    if (listed.exitCode == 0) {
      return parseFontFamilies(listed.stdout as String);
    }
  } on Object {
    // No fontconfig tools: only the system default is offered.
  }
  return const [];
}

/// The distinct families of `fc-list`'s [output], one a line, sorted.
List<String> parseFontFamilies(String output) => {
  for (final line in output.split('\n').map((line) => line.trim()))
    if (line.isNotEmpty) line,
}.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
