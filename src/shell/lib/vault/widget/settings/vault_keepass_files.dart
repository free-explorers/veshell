import 'dart:io';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/file_chooser/model/file_chooser_request/file_chooser_request.serializable.dart';
import 'package:shell/file_chooser/widget/file_chooser_dialog.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_settings.dart';

/// The KeePass database the provider reads, and its key file: chosen by the
/// user, never found for them.
class VaultKeePassFiles extends HookConsumerWidget {
  const VaultKeePassFiles({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final database = ref.watch(vaultKeePassDatabaseProvider);
    final keyFile = ref.watch(vaultKeePassKeyFileProvider);
    // KeePassXC's last database, where the chooser opens until one is chosen.
    final suggestion = useMemoized(
      () => database == null
          ? keePassXcLastDatabase(Platform.environment['HOME'])
          : Future<String?>.value(),
      [database],
    );
    final suggested = useFuture(suggestion).data;

    Future<void> choose(String path, String title, String? current) async {
      final file = await showKeePassFileChooser(
        context,
        title: title,
        current: current,
        databases: path == vaultKeePassDatabasePath,
      );
      if (file != null) {
        setVaultKeePassFile(ref, path, file);
      }
    }

    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 16, bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(l10n.vaultDatabase),
            subtitle: Text(
              database ?? l10n.vaultNoDatabase(vaultName('keepass')),
            ),
            trailing: TextButton(
              onPressed: () => choose(
                vaultKeePassDatabasePath,
                l10n.vaultChooseDatabase,
                database ?? suggested,
              ),
              child: Text(l10n.vaultChoose),
            ),
          ),
          ListTile(
            title: Text(l10n.vaultKeyFile),
            subtitle: Text(keyFile ?? l10n.vaultNoKeyFile),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (keyFile != null)
                  IconButton(
                    tooltip: l10n.vaultRemoveKeyFile,
                    icon: const Icon(MdiIcons.close),
                    onPressed: () =>
                        setVaultKeePassFile(ref, vaultKeePassKeyFilePath, null),
                  ),
                TextButton(
                  onPressed: () => choose(
                    vaultKeePassKeyFilePath,
                    l10n.vaultChooseKeyFile,
                    keyFile ?? database,
                  ),
                  child: Text(l10n.vaultChoose),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Chooses a file with the shell's file chooser, opened on [current]: a
/// KeePass database if [databases], else any file. Its path, or null.
Future<String?> showKeePassFileChooser(
  BuildContext context, {
  required String title,
  required String? current,
  required bool databases,
}) {
  final l10n = context.l10n;
  final request = FileChooserRequestMessage(
    requestHandle: '',
    consentToken: 0,
    appName: vaultName('keepass'),
    title: title,
    mode: FileChooserMode.open,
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
    currentFile: current,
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
