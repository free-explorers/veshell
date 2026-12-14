const _group = '[Default Applications]';

/// The `mimeapps.list` [content] with [defaults] (the desktop file that opens
/// each MIME type) in its default applications; everything else of the file
/// is kept as it is.
String withDefaultApplications(String content, Map<String, String> defaults) {
  final lines = content.trimRight().isEmpty
      ? <String>[]
      : content.trimRight().split('\n');
  final output = <String>[];
  final remaining = Map.of(defaults);
  var inGroup = false;

  void writeRemaining() {
    // Before the blank lines that end the group.
    var end = output.length;
    while (end > 0 && output[end - 1].trim().isEmpty) {
      end--;
    }
    output.insertAll(end, [
      for (final MapEntry(:key, :value) in remaining.entries) '$key=$value',
    ]);
    remaining.clear();
  }

  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.startsWith('[')) {
      if (inGroup) {
        writeRemaining();
      }
      inGroup = trimmed == _group;
    } else if (inGroup && !trimmed.startsWith('#') && trimmed.contains('=')) {
      final key = trimmed.substring(0, trimmed.indexOf('=')).trim();
      if (defaults.containsKey(key)) {
        if (remaining.remove(key) case final desktopFile?) {
          output.add('$key=$desktopFile');
        }
        continue;
      }
    }
    output.add(line);
  }
  if (remaining.isNotEmpty) {
    if (!inGroup) {
      if (output.isNotEmpty) {
        output.add('');
      }
      output.add(_group);
    }
    writeRemaining();
  }
  return '${output.join('\n')}\n';
}
