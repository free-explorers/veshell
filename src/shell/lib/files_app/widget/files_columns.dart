import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/file_explorer_settings.dart';
import 'package:shell/file_explorer/widget/file_explorer_view.dart';
import 'package:shell/file_explorer/widget/files_drag.dart';
import 'package:shell/files_app/model/files_navigation.dart';
import 'package:shell/files_app/provider/files_listing.dart';
import 'package:shell/files_app/widget/files_entry_icon.dart';
import 'package:shell/files_app/widget/files_rename_field.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The parent folder, as narrower context: the current folder is highlighted
/// in it.
class FilesParentColumn extends ConsumerWidget {
  const FilesParentColumn({
    required this.path,
    required this.roots,
    required this.rowExtent,
    required this.onTap,
    this.onSecondaryTap,
    this.renamingPath,
    this.onRenameDone,
    this.leavingPaths = const {},
    this.dragDataFor,
    this.onDrop,
    this.onSpringLoad,
    super.key,
  });

  final String path;

  /// The entries an operation is taking out of their folder.
  final Set<String> leavingPaths;

  /// The entry whose name is edited in place, when it is one of these.
  final String? renamingPath;
  final void Function(String path, String? name)? onRenameDone;

  /// The roots whose parent is the Places level.
  final Set<String> roots;
  final double rowExtent;
  final ValueChanged<FileEntry> onTap;

  /// Opens the context menu for an entry of the parent folder.
  final void Function(FileEntry entry, Offset globalPosition)? onSecondaryTap;
  final FilesDragData Function(FileEntry entry, String directory)? dragDataFor;
  final void Function(FilesDragData data, String folder)? onDrop;
  final ValueChanged<FileEntry>? onSpringLoad;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final parent = filesParentOf(path, roots: roots);
    if (parent == null) {
      return const SizedBox.shrink();
    }
    final entries = sortedEntriesOf(ref, DirectoryPath(parent));
    // The places are roots to go to, not entries to move.
    final places = isFilesPseudoPath(parent);
    // Neither are they, nor the trash's contents, dragged or dropped on.
    final fixed = places || isInTrashFiles(parent);
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: FilesEntryColumn(
        key: ValueKey(('parent', parent)),
        path: parent,
        entries: entries,
        highlightedPath: path,
        rowExtent: rowExtent,
        compact: true,
        onTap: onTap,
        renamingPath: renamingPath,
        onRenameDone: onRenameDone,
        leavingPaths: leavingPaths,
        // Beside the entries, a right click is for no entry: nothing.
        onSecondaryTap: onSecondaryTap == null || places
            ? null
            : (entry, position) {
                if (entry != null) {
                  onSecondaryTap!(entry, position);
                }
              },
        dragDataFor: dragDataFor == null || fixed
            ? null
            : (entry) => dragDataFor!(entry, parent),
        onDrop: fixed ? null : onDrop,
        onSpringLoad: onSpringLoad,
      ),
    );
  }
}

/// One folder's entries as a list, the [highlightedPath] entry filled and
/// kept in view.
class FilesEntryColumn extends HookConsumerWidget {
  const FilesEntryColumn({
    required this.path,
    required this.entries,
    required this.highlightedPath,
    required this.rowExtent,
    required this.onTap,
    this.markedPaths = const {},
    this.leavingPaths = const {},
    this.renamingPath,
    this.onRenameDone,
    this.onSecondaryTap,
    this.selectionMode = false,
    this.dragDataFor,
    this.onLongPress,
    this.onDrop,
    this.onSpringLoad,
    this.initialScrollOffset = 0,
    this.onScrolled,
    this.compact = false,
    super.key,
  });

  /// The folder listed.
  final String path;
  final AsyncValue<List<FileEntry>> entries;
  final String? highlightedPath;
  final double rowExtent;
  final ValueChanged<FileEntry> onTap;

  /// The entries picked besides the highlighted one.
  final Set<String> markedPaths;

  /// The entries an operation is taking out of the folder: dimmed, and
  /// past clicking, until they go.
  final Set<String> leavingPaths;

  /// The entry whose name is edited in place.
  final String? renamingPath;
  final void Function(String path, String? name)? onRenameDone;

  /// Opens the context menu, for an entry or (null) for the folder.
  final void Function(FileEntry? entry, Offset globalPosition)? onSecondaryTap;

  /// The touch selection mode: check boxes on the rows.
  final bool selectionMode;

  /// What dragging an entry carries; null for entries that cannot be dragged.
  final FilesDragData Function(FileEntry entry)? dragDataFor;

  /// A long press picked an entry up.
  final ValueChanged<FileEntry>? onLongPress;

  /// Takes entries dropped into a folder: one of the rows, or the folder
  /// listed itself.
  final void Function(FilesDragData data, String folder)? onDrop;

  /// A drag hovered a folder row long enough to open it.
  final ValueChanged<FileEntry>? onSpringLoad;
  final double initialScrollOffset;
  final ValueChanged<double>? onScrolled;

  /// Context columns leave the details out.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = useScrollController(
      initialScrollOffset: initialScrollOffset,
    );
    final showDetails = ref.watch(
      fileExplorerSettingsProvider.select((settings) => settings.showDetails),
    );
    final entryList = entries.value;
    final extent = showDetails && !compact ? rowExtent + 16 : rowExtent;
    final index = entryList?.indexWhere(
      (entry) => entry.path.path == highlightedPath,
    );

    // Keep the highlighted entry in view, so the keyboard never moves the
    // selection off screen.
    useEffect(() {
      if (index == null || index < 0) {
        return null;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!controller.hasClients) {
          return;
        }
        final position = controller.position;
        final top = index * extent;
        final bottom = top + extent;
        final viewTop = position.pixels;
        final viewBottom = viewTop + position.viewportDimension;
        if (top < viewTop) {
          controller.jumpTo(top);
        } else if (bottom > viewBottom) {
          controller.jumpTo(
            (bottom - position.viewportDimension).clamp(
              0,
              position.maxScrollExtent,
            ),
          );
        }
      });
      return null;
    }, [index, extent]);

    final onSecondaryTap = this.onSecondaryTap;
    final dragDataFor = this.dragDataFor;
    final onDrop = this.onDrop;
    final l10n = context.l10n;
    var list = entries.when(
      skipLoadingOnReload: true,
      data: (entryList) => entryList.isEmpty
          ? const FileEmptyDirectory(isFiltered: false)
          : NotificationListener<ScrollEndNotification>(
              onNotification: (notification) {
                onScrolled?.call(notification.metrics.pixels);
                return false;
              },
              child: ListView.builder(
                controller: controller,
                itemExtent: extent,
                itemCount: entryList.length,
                itemBuilder: (context, index) {
                  final entry = entryList[index];
                  final path = entry.path.path;
                  final picked = markedPaths.contains(path);
                  Widget row = _EntryRow(
                    entry: entry,
                    highlighted: selectionMode
                        ? picked
                        : path == highlightedPath || picked,
                    checked: selectionMode ? picked : null,
                    showDetails: showDetails && !compact,
                    onTap: () => onTap(entry),
                    onSecondaryTap: onSecondaryTap == null
                        ? null
                        : (position) => onSecondaryTap(entry, position),
                    onRenameDone: path == renamingPath
                        ? (name) => onRenameDone?.call(path, name)
                        : null,
                  );
                  if (dragDataFor != null && path != renamingPath) {
                    final data = dragDataFor(entry);
                    row = FilesDraggable(
                      data: data,
                      label: data.paths.length == 1
                          ? p.basename(data.paths.single)
                          : l10n.itemCount(data.paths.length),
                      icon: filesDragIcon(
                        data.paths,
                        isDirectory: entry.isDirectory,
                      ),
                      onLongPressStart: onLongPress == null
                          ? null
                          : () => onLongPress!(entry),
                      child: row,
                    );
                  }
                  if (entry.isDirectory && onDrop != null) {
                    row = FilesDropTarget(
                      folder: path,
                      onDrop: onDrop,
                      onSpringLoad: onSpringLoad == null
                          ? null
                          : () => onSpringLoad!(entry),
                      child: row,
                    );
                  }
                  final isLeaving = leavingPaths.contains(path);
                  return IgnorePointer(
                    ignoring: isLeaving,
                    child: AnimatedOpacity(
                      opacity: isLeaving ? 0.4 : 1,
                      duration: const Duration(milliseconds: 150),
                      child: row,
                    ),
                  );
                },
              ),
            ),
      error: (error, _) =>
          FileDirectoryError(path: DirectoryPath(path), error: error),
      loading: () => const Center(child: CircularProgressIndicator()),
    );
    if (onDrop != null) {
      // Beside the folder rows, a drop lands in the folder listed: from
      // another tile, or from the parent column into the current folder.
      list = FilesDropTarget(folder: path, onDrop: onDrop, child: list);
    }
    if (onSecondaryTap == null) {
      return list;
    }
    // A click beside the entries is for the folder itself.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (details) =>
          onSecondaryTap(null, details.globalPosition),
      child: list,
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    required this.entry,
    required this.highlighted,
    required this.showDetails,
    required this.onTap,
    this.checked,
    this.onSecondaryTap,
    this.onRenameDone,
  });

  final FileEntry entry;
  final bool highlighted;

  /// In the selection mode, whether the entry is picked; null otherwise.
  final bool? checked;
  final bool showDetails;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onSecondaryTap;

  /// Set while the name is edited in place: the new name, or null to keep
  /// it.
  final ValueChanged<String?>? onRenameDone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final nameColor = highlighted
        ? colorScheme.onPrimaryContainer
        : colorScheme.onSurface;
    final nameStyle = theme.textTheme.bodyMedium?.copyWith(
      color: entry.isHidden ? nameColor.withValues(alpha: 0.6) : nameColor,
    );
    final onRenameDone = this.onRenameDone;
    final Widget name = onRenameDone != null
        ? FilesRenameField(
            name: entry.name,
            isDirectory: entry.isDirectory,
            onDone: onRenameDone,
            style: theme.textTheme.bodyMedium,
          )
        : Text(
            entry.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: nameStyle,
          );
    return Material(
      color: highlighted ? colorScheme.primaryContainer : Colors.transparent,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        canRequestFocus: false,
        // Inert while the name is edited: a click is for the field.
        onTap: onRenameDone == null ? onTap : null,
        onSecondaryTapUp: onSecondaryTap == null || onRenameDone != null
            ? null
            : (details) => onSecondaryTap!(details.globalPosition),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              if (checked case final checked?)
                IgnorePointer(
                  child: Checkbox(value: checked, onChanged: (_) {}),
                ),
              FilesEntryIcon(entry: entry, isDimmed: entry.isHidden),
              const SizedBox(width: 12),
              Expanded(
                child: !showDetails || onRenameDone != null
                    ? name
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          name,
                          const SizedBox(height: 2),
                          FileEntryDetails(
                            entry: entry,
                            modifiedLabel: entry.modified == null
                                ? null
                                : formatModifiedDate(
                                    entry.modified!,
                                    now: DateTime.now(),
                                    locale: Localizations.localeOf(
                                      context,
                                    ).toString(),
                                  ),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: highlighted
                                  ? colorScheme.onPrimaryContainer.withValues(
                                      alpha: 0.6,
                                    )
                                  : colorScheme.onSurfaceVariant.withValues(
                                      alpha: 0.7,
                                    ),
                            ),
                          ),
                        ],
                      ),
              ),
              if (entry.isDirectory) const ShellIcon(MdiIcons.chevronRight),
            ],
          ),
        ),
      ),
    );
  }
}
