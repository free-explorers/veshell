import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_preview/widget/file_preview_view.dart';
import 'package:shell/files_app/widget/files_entry_icon.dart';
import 'package:shell/files_app/widget/files_folder_preview.dart';
import 'package:shell/files_app/widget/files_rename_field.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The selected entry: a file's content preview with an Open action, or a
/// folder as a slideshow of its files: content to look at, never a third list.
class FilesPreviewPane extends StatelessWidget {
  const FilesPreviewPane({
    required this.entry,
    required this.selectionCount,
    required this.actions,
    required this.onOpen,
    required this.renaming,
    required this.onRenameDone,
    this.onRename,
    this.onClose,
    super.key,
  });

  final FileEntry? entry;

  /// How many entries are picked: past one, they are counted rather than
  /// one of them previewed.
  final int selectionCount;

  /// What can be done to the entry, in the header beside Open.
  final List<FilesEntryAction> actions;

  /// Edits the entry's name in the header: the pencil by it; null when it
  /// cannot be renamed.
  final VoidCallback? onRename;

  /// Whether the name is edited in the header, until [onRenameDone] tells
  /// the new name (null when given up).
  final bool renaming;
  final ValueChanged<String?> onRenameDone;
  final ValueChanged<FileEntry> onOpen;

  /// Closes a full-tile preview (the narrow layout).
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final entry = this.entry;
    final theme = Theme.of(context);
    if (selectionCount > 1) {
      return Center(
        child: Text(
          context.l10n.selectedItemsCount(selectionCount),
          style: theme.textTheme.titleMedium,
        ),
      );
    }
    // The content changes in place: no fade between entries.
    return entry == null
        ? const SizedBox.expand()
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
                    child: Row(
                      children: [
                        if (onClose != null)
                          IconButton(
                            tooltip: context.l10n.close,
                            onPressed: onClose,
                            icon: const ShellIcon(MdiIcons.arrowLeft),
                          )
                        else
                          const SizedBox(width: 8),
                        FilesEntryIcon(entry: entry),
                        const SizedBox(width: 12),
                        Expanded(
                          child: renaming
                              ? FilesRenameField(
                                  name: entry.name,
                                  isDirectory: entry.isDirectory,
                                  onDone: onRenameDone,
                                  style: theme.textTheme.titleMedium,
                                )
                              : Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        entry.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.titleMedium,
                                      ),
                                    ),
                                    if (onRename case final onRename?) ...[
                                      const SizedBox(width: 6),
                                      IconButton(
                                        tooltip: context.l10n.rename,
                                        visualDensity: VisualDensity.compact,
                                        onPressed: onRename,
                                        icon: const ShellIcon(
                                          MdiIcons.pencilOutline,
                                          size: 18,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                        ),
                        _HeaderActions(
                          // Rebuilt for each entry: no menu left open on the
                          // last one.
                          key: ValueKey(entry.path),
                          actions: actions,
                          // What the name (at least a few words of it), the
                          // icons and Open leave.
                          room:
                              width -
                              (onClose != null ? 48 : 8) -
                              36 -
                              _nameLeastWidth -
                              (onRename != null ? _pencilWidth : 0) -
                              (entry.isDirectory ? 0 : _openButtonWidth) -
                              20,
                        ),
                        if (!entry.isDirectory)
                          FilledButton.icon(
                            onPressed: () => onOpen(entry),
                            icon: const ShellIcon(MdiIcons.openInNew),
                            label: Text(context.l10n.open),
                          ),
                      ],
                    ),
                  );
                },
              ),
              // The content on the pane itself: no inset frame around it.
              Expanded(
                child: entry.isDirectory
                    ? FilesFolderPreview(
                        // A folder of its own: shown from its first file.
                        key: ValueKey(entry.path),
                        folder: entry,
                      )
                    : FilePreviewView(path: entry.path),
              ),
            ],
          );
  }
}

/// The least of the previewed entry's name shown beside its actions.
const _nameLeastWidth = 96.0;

/// The rename pencil by the name, and the space before it.
const _pencilWidth = 46.0;

/// The size of the header's action icons: smaller than the title's line.
const _actionIconSize = 20.0;

/// About the width of the Open button.
const _openButtonWidth = 112.0;

/// An action on the previewed entry.
class FilesEntryAction {
  const FilesEntryAction(this.label, this.icon, this.onPressed);

  final String label;
  final IconData icon;
  final VoidCallback onPressed;
}

/// The previewed entry's [actions] as icon buttons, as many as the header
/// leaves room for; the others in a menu behind a last button.
class _HeaderActions extends StatelessWidget {
  const _HeaderActions({required this.actions, required this.room, super.key});

  final List<FilesEntryAction> actions;

  /// The width the buttons may take.
  final double room;

  /// The width of an icon button.
  static const _buttonWidth = 40.0;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) {
      return const SizedBox.shrink();
    }
    var inline = (room.clamp(0, 1000) / _buttonWidth).floor();
    if (inline < actions.length) {
      // One place for the menu's button.
      inline = (inline - 1).clamp(0, actions.length);
    }
    final shown = actions.take(inline);
    final folded = actions.skip(inline).toList();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final action in shown)
          IconButton(
            tooltip: action.label,
            visualDensity: VisualDensity.compact,
            onPressed: action.onPressed,
            icon: ShellIcon(action.icon, size: _actionIconSize),
          ),
        if (folded.isNotEmpty)
          MenuAnchor(
            menuChildren: [
              for (final action in folded)
                MenuItemButton(
                  leadingIcon: ShellIcon(action.icon),
                  onPressed: action.onPressed,
                  child: Text(action.label),
                ),
            ],
            builder: (context, controller, _) => IconButton(
              tooltip: context.l10n.more,
              visualDensity: VisualDensity.compact,
              onPressed: () =>
                  controller.isOpen ? controller.close() : controller.open(),
              icon: const ShellIcon(
                MdiIcons.dotsVertical,
                size: _actionIconSize,
              ),
            ),
          ),
        const SizedBox(width: 4),
      ],
    );
  }
}
