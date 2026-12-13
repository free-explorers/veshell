import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/window/widget/placeholder_card_content.dart';

/// A folder, as a native tile's placeholder input (the folder Files shows,
/// the one a Terminal starts in): [text] names it as its tab does (`~` for
/// the home directory). It takes an absolute path, or one from `~`, of a
/// folder that is there, and hands [onChanged] its absolute path.
class DirectoryInput extends StatelessWidget {
  const DirectoryInput({
    required this.text,
    required this.maxWidth,
    required this.onChanged,
    super.key,
  });

  final String text;
  final double maxWidth;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => PlaceholderInput(
    text: text,
    maxWidth: maxWidth,
    onSubmitted: (text) {
      final path = placeholderDirectory(
        text,
        homeDirectory: Platform.environment['HOME'],
      );
      if (path == null) {
        return false;
      }
      onChanged(path);
      return true;
    },
  );
}

/// The folder [text] names, from the root or from `~` ([homeDirectory]),
/// when it is there; else null.
String? placeholderDirectory(String text, {String? homeDirectory}) {
  var path = text.trim();
  if (homeDirectory != null && homeDirectory.isNotEmpty) {
    if (path == '~') {
      path = homeDirectory;
    } else if (path.startsWith('~/')) {
      path = p.join(homeDirectory, path.substring(2));
    }
  }
  if (!p.isAbsolute(path)) {
    return null;
  }
  path = p.normalize(path);
  return Directory(path).existsSync() ? path : null;
}
