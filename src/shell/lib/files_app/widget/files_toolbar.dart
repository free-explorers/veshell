import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/widget/file_explorer_view.dart';
import 'package:shell/files_app/model/files_navigation.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// Up, the breadcrumb and the view options.
class FilesToolbar extends StatelessWidget {
  const FilesToolbar({
    required this.state,
    required this.onNavigate,
    required this.roots,
    required this.touch,
    this.onEmptyTrash,
    super.key,
  });

  final FilesNativeState state;
  final void Function(FilesNativeState Function(FilesNativeState)) onNavigate;

  /// The roots whose parent is the Places level.
  final Set<String> roots;
  final bool touch;

  /// Shown in a trash that holds something.
  final VoidCallback? onEmptyTrash;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final density = touch ? VisualDensity.standard : VisualDensity.compact;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          IconButton(
            visualDensity: density,
            tooltip: l10n.up,
            onPressed: filesParentOf(state.path, roots: roots) == null
                ? null
                : () => onNavigate((s) => s.up(roots: roots)),
            icon: const ShellIcon(MdiIcons.arrowLeft),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FileBreadcrumb(
              path: DirectoryPath(state.path),
              onOpenDirectory: (path) => onNavigate((s) => s.goTo(path.path)),
            ),
          ),
          const SizedBox(width: 8),
          if (onEmptyTrash case final onEmptyTrash?) ...[
            TextButton.icon(
              onPressed: onEmptyTrash,
              icon: const ShellIcon(MdiIcons.deleteForeverOutline),
              label: Text(l10n.emptyTrash),
            ),
            const SizedBox(width: 8),
          ],
          const FileViewOptionsButton(),
        ],
      ),
    );
  }
}

/// The toolbar of the touch selection mode: how many entries are picked,
/// and what can be done with them.
class FilesSelectionBar extends StatelessWidget {
  const FilesSelectionBar({
    required this.count,
    required this.onClose,
    required this.onSelectAll,
    required this.onCopy,
    required this.onTrash,
    this.onCut,
    this.onRename,
    this.onRestore,
    this.inTrash = false,
    super.key,
  });

  final int count;
  final VoidCallback onClose;
  final VoidCallback onSelectAll;
  final VoidCallback? onCut;
  final VoidCallback onCopy;
  final VoidCallback onTrash;
  final VoidCallback? onRename;
  final VoidCallback? onRestore;

  /// In a trash, the entries delete for good.
  final bool inTrash;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final material = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    IconButton action(String tooltip, IconData icon, VoidCallback onPressed) =>
        IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          icon: ShellIcon(icon),
        );
    return ColoredBox(
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          children: [
            action(l10n.close, MdiIcons.close, onClose),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.selectedItemsCount(count),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
            ),
            action(
              material.selectAllButtonLabel,
              MdiIcons.selectAll,
              onSelectAll,
            ),
            if (onRestore case final onRestore?)
              action(l10n.restore, MdiIcons.restore, onRestore),
            if (onCut case final onCut?)
              action(material.cutButtonLabel, MdiIcons.contentCut, onCut),
            action(material.copyButtonLabel, MdiIcons.contentCopy, onCopy),
            if (onRename case final onRename?)
              action(l10n.rename, MdiIcons.renameOutline, onRename),
            if (inTrash)
              action(l10n.deleteForever, MdiIcons.deleteForeverOutline, onTrash)
            else
              action(l10n.moveToTrash, MdiIcons.trashCanOutline, onTrash),
          ],
        ),
      ),
    );
  }
}
