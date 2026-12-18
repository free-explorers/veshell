import 'dart:async';

import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/files_app/model/files_shortcut.dart';
import 'package:shell/files_app/provider/files_controller.dart';
import 'package:shell/files_app/widget/files_preview_pane.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The items of a Files tile's context menu, for [entry] (null for the
/// folder shown itself).
///
/// With [parentFolder], the entry is one of the parent column: the items act
/// on it alone, where it is, and show no shortcut (the shortcuts are the
/// selection's).
List<Widget> filesMenuItems(
  BuildContext context,
  FilesController files, {
  required FileEntry? entry,
  required String? parentFolder,
  required bool canUndo,
}) {
  final l10n = context.l10n;
  final material = MaterialLocalizations.of(context);
  final inParent = parentFolder != null && entry != null;
  final folder = parentFolder ?? files.state.path;
  final folderInTrash = isTrashFilesFolder(folder);
  final folderTrashed = isInTrashFiles(folder);
  final terminal = files.terminal;
  List<String> targets() => inParent ? [entry.path.path] : files.selection();
  MenuItemButton item(
    String label,
    IconData icon,
    VoidCallback? onPressed, [
    SingleActivator? shortcut,
  ]) => MenuItemButton(
    leadingIcon: ShellIcon(icon),
    shortcut: inParent ? null : shortcut,
    onPressed: onPressed,
    child: Text(label),
  );
  final copyItem = item(
    material.copyButtonLabel,
    MdiIcons.contentCopy,
    () => files.copy(cut: false, paths: targets()),
    FilesShortcut.copy.activator,
  );
  final pasteItem = item(
    material.pasteButtonLabel,
    MdiIcons.contentPaste,
    () => unawaited(files.paste(into: folder)),
    FilesShortcut.paste.activator,
  );
  final selectAllItem = item(
    material.selectAllButtonLabel,
    MdiIcons.selectAll,
    files.selectAll,
    FilesShortcut.selectAll.activator,
  );

  /// Runs [request] on the targets, which leave the folder.
  void removeTargets(FileOperationRequest Function(List<String>) request) {
    final paths = targets();
    if (inParent) {
      unawaited(files.removeFromParent(paths.single, folder, request(paths)));
    } else {
      files.removeFromFolder(paths, request(paths));
    }
  }

  void trashTargets() =>
      removeTargets((paths) => files.removeRequest(paths, folder: folder));
  void restoreTargets() =>
      removeTargets((paths) => FileRestoreRequest(paths: paths));

  void renameTarget() {
    if (inParent) {
      files.renameInList(entry.path.path);
    } else {
      files.startRename();
    }
  }

  final single = inParent || files.selection().length <= 1;
  if (folderTrashed && !folderInTrash) {
    // A trashed folder's contents are only looked at and copied out.
    if (entry == null) {
      return [selectAllItem];
    }
    return [
      if (single)
        item(l10n.open, MdiIcons.openInNew, () => files.openEntry(entry)),
      copyItem,
    ];
  }
  if (folderInTrash) {
    if (entry == null) {
      return [
        item(l10n.emptyTrash, MdiIcons.trashCanOutline, files.emptyTrash),
        selectAllItem,
      ];
    }
    return [
      item(l10n.restore, MdiIcons.restore, restoreTargets),
      copyItem,
      const Divider(),
      item(
        l10n.deleteForever,
        MdiIcons.deleteForeverOutline,
        trashTargets,
        FilesShortcut.trash.activator,
      ),
    ];
  }
  final terminalItem = item(
    l10n.openTerminalHere,
    MdiIcons.console,
    () => files.openTerminalHere(
      entry != null && entry.isDirectory ? entry.path.path : folder,
    ),
  );
  if (entry == null) {
    return [
      if (terminal != null && !isFilesPseudoPath(folder)) terminalItem,
      if (!isFilesPseudoPath(folder)) const Divider(),
      item(
        l10n.newFolder,
        MdiIcons.folderPlusOutline,
        files.newFolder,
        FilesShortcut.newFolder.activator,
      ),
      pasteItem,
      const Divider(),
      selectAllItem,
      item(
        l10n.undo,
        MdiIcons.undo,
        canUndo ? () => unawaited(files.undo()) : null,
        FilesShortcut.undo.activator,
      ),
    ];
  }
  return [
    if (single)
      item(l10n.open, MdiIcons.openInNew, () => files.openEntry(entry)),
    if (terminal != null && single && entry.isDirectory) terminalItem,
    if (single) const Divider(),
    item(
      material.cutButtonLabel,
      MdiIcons.contentCut,
      () => files.copy(cut: true, paths: targets()),
      FilesShortcut.cut.activator,
    ),
    copyItem,
    pasteItem,
    const Divider(),
    if (single)
      item(
        l10n.rename,
        MdiIcons.renameOutline,
        renameTarget,
        FilesShortcut.rename.activator,
      ),
    item(
      l10n.moveToTrash,
      MdiIcons.trashCanOutline,
      trashTargets,
      FilesShortcut.trash.activator,
    ),
  ];
}

/// The actions on [entry] shown in the preview's header: the selection
/// bar's, for this one entry.
List<FilesEntryAction> filesEntryActions(
  BuildContext context,
  FilesController files,
  FileEntry entry,
) {
  if (files.inPlaces) {
    return const [];
  }
  final l10n = context.l10n;
  final material = MaterialLocalizations.of(context);
  final path = entry.path.path;
  void remove() => files.removeFromFolder([path], files.removeRequest([path]));
  final copyAction = FilesEntryAction(
    material.copyButtonLabel,
    MdiIcons.contentCopy,
    () => files.copy(cut: false, paths: [path]),
  );
  if (files.inTrash) {
    return [
      FilesEntryAction(
        l10n.restore,
        MdiIcons.restore,
        () => files.removeFromFolder([path], FileRestoreRequest(paths: [path])),
      ),
      copyAction,
      FilesEntryAction(
        l10n.deleteForever,
        MdiIcons.deleteForeverOutline,
        remove,
      ),
    ];
  }
  // A trashed folder's entries are only looked at and copied out.
  if (files.trashed) {
    return [copyAction];
  }
  return [
    FilesEntryAction(
      material.cutButtonLabel,
      MdiIcons.contentCut,
      () => files.copy(cut: true, paths: [path]),
    ),
    copyAction,
    FilesEntryAction(l10n.moveToTrash, MdiIcons.trashCanOutline, remove),
  ];
}
