import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/file_chooser/model/file_chooser_request/file_chooser_request.serializable.dart';
import 'package:shell/file_chooser/widget/file_chooser_dialog.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/vault/model/vault_provider.dart';

/// Chooses a file with the shell's file chooser, opened on [current]: a
/// KeePass database if [databases], else any file. Its path, or null.
///
/// With [save], where to write a new one: [current] is the name and the
/// folder offered.
Future<String?> showKeePassFileChooser(
  BuildContext context, {
  required String title,
  required String? current,
  required bool databases,
  bool save = false,
}) {
  final l10n = context.l10n;
  final request = FileChooserRequestMessage(
    requestHandle: '',
    consentToken: 0,
    appName: vaultKindName('keepass'),
    title: title,
    mode: save ? FileChooserMode.save : FileChooserMode.open,
    multiple: false,
    directory: false,
    files: const [],
    filters: [
      if (databases)
        FileChooserFilterMessage(
          name: l10n.vaultDatabases,
          patterns: [FileChooserPatternMessage(kind: 0, pattern: '*.kdbx')],
        ),
      FileChooserFilterMessage(
        name: l10n.allFiles,
        patterns: [FileChooserPatternMessage(kind: 0, pattern: '*')],
      ),
    ],
    currentFile: save ? null : current,
    currentName: save && current != null ? p.basename(current) : null,
    currentFolder: current == null ? null : p.dirname(current),
  );
  return showDialog<String>(
    context: context,
    builder: (context) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 620),
        child: FileChooserDialog(
          request: request,
          onApprove: (uris) => Navigator.of(
            context,
          ).pop(uris.isEmpty ? null : Uri.parse(uris.first).toFilePath()),
          onCancel: () => Navigator.of(context).pop(),
        ),
      ),
    ),
  );
}

/// The database KeePassXC opened last ([home]`/.cache/keepassxc/keepassxc.ini`),
/// if it is still there: only offered, never used unless chosen.
Future<String?> keePassXcLastDatabase(String? home) async {
  if (home == null || home.isEmpty) {
    return null;
  }
  try {
    final lines = await File(
      p.join(home, '.cache', 'keepassxc', 'keepassxc.ini'),
    ).readAsLines();
    for (final line in lines) {
      const key = 'LastActiveDatabase=';
      if (!line.startsWith(key)) {
        continue;
      }
      final path = line.substring(key.length).trim();
      if (path.isNotEmpty && File(path).existsSync()) {
        return path;
      }
    }
  } on FileSystemException {
    // No KeePassXC.
  }
  return null;
}
