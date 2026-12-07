import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/files_app/model/file_operations.dart';
import 'package:shell/files_app/provider/files_tasks.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The bottom of a Files tile: its operations' conflicts, progress, failures
/// and undo, one row each, in the tile rather than in dialogs over it.
class FilesTaskBar extends ConsumerWidget {
  const FilesTaskBar({required this.windowId, this.onUndo, super.key});

  final PersistentWindowId windowId;

  /// Undoes the last operation, then selects what it brought back.
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(filesTasksProvider(windowId)).tasks;
    final visible = [
      for (final task in tasks)
        if (_shows(task)) task,
    ];
    return AnimatedSize(
      duration: const Duration(milliseconds: 150),
      alignment: Alignment.topCenter,
      child: visible.isEmpty
          ? const SizedBox(width: double.infinity)
          : Material(
              color: Theme.of(context).colorScheme.surfaceContainer,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  for (final task in visible)
                    _TaskRow(
                      key: ValueKey(task.id),
                      windowId: windowId,
                      task: task,
                      onUndo: onUndo,
                    ),
                ],
              ),
            ),
    );
  }

  /// A new folder or a rename under way shows in the list itself.
  static bool _shows(FilesTask task) => switch (task) {
    FilesTaskRunning(:final request) =>
      request is! FileCreateFolderRequest && request is! FileRenameRequest,
    _ => true,
  };
}

class _TaskRow extends HookConsumerWidget {
  const _TaskRow({
    required this.windowId,
    required this.task,
    required this.onUndo,
    super.key,
  });

  final PersistentWindowId windowId;
  final FilesTask task;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final tasks = ref.read(filesTasksProvider(windowId).notifier);
    final applyToAll = useState(false);
    final task = this.task;

    Widget row({
      required Widget leading,
      required Widget label,
      List<Widget> actions = const [],
      Widget? below,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              leading,
              const SizedBox(width: 12),
              Expanded(child: label),
              ...actions,
            ],
          ),
          ?below,
        ],
      ),
    );

    Text text(String value) =>
        Text(value, maxLines: 2, overflow: TextOverflow.ellipsis);

    final close = IconButton(
      tooltip: l10n.close,
      visualDensity: VisualDensity.compact,
      onPressed: () => tasks.dismiss(task.id),
      icon: const ShellIcon(MdiIcons.close),
    );

    switch (task) {
      case FilesTaskResolving(:final conflict, :final remaining):
        void resolve(FileConflictResolution resolution) =>
            tasks.resolve(task.id, resolution, applyToAll: applyToAll.value);
        return row(
          leading: ShellIcon(
            MdiIcons.contentDuplicate,
            color: theme.colorScheme.primary,
          ),
          label: text(
            l10n.fileAlreadyExistsHere(p.basename(conflict.existing)),
          ),
          actions: [
            TextButton(
              onPressed: () => tasks.cancel(task.id),
              child: Text(l10n.cancel),
            ),
          ],
          below: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              if (remaining > 0)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(
                      value: applyToAll.value,
                      onChanged: (value) => applyToAll.value = value ?? false,
                    ),
                    Text(l10n.applyToAllCount(remaining + 1)),
                  ],
                ),
              TextButton(
                onPressed: () => resolve(FileConflictResolution.skip),
                child: Text(l10n.skip),
              ),
              TextButton(
                onPressed: () => resolve(FileConflictResolution.keepBoth),
                child: Text(l10n.keepBoth),
              ),
              FilledButton.tonal(
                onPressed: () => resolve(FileConflictResolution.replace),
                child: Text(l10n.replace),
              ),
            ],
          ),
        );
      case FilesTaskRunning(:final request, :final progress):
        return row(
          leading: const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          label: text(_runningLabel(l10n, request)),
          actions: [
            TextButton(
              onPressed: () => tasks.cancel(task.id),
              child: Text(l10n.cancel),
            ),
          ],
          below: Padding(
            padding: const EdgeInsets.only(top: 6, right: 8),
            child: LinearProgressIndicator(value: progress?.fraction),
          ),
        );
      case FilesTaskFailed(:final error):
        return row(
          leading: ShellIcon(
            MdiIcons.alertCircleOutline,
            color: theme.colorScheme.error,
          ),
          label: text(fileErrorMessage(l10n, error)),
          actions: [close],
        );
      case FilesTaskDone(:final request, :final count):
        return row(
          leading: ShellIcon(MdiIcons.check, color: theme.colorScheme.primary),
          label: text(_doneLabel(l10n, request, count)),
          actions: [
            if (request is! FileUndoRequest && onUndo != null)
              TextButton(onPressed: onUndo, child: Text(l10n.undo)),
            close,
          ],
        );
    }
  }

  static String _runningLabel(
    AppLocalizations l10n,
    FileOperationRequest request,
  ) => switch (request) {
    FileTransferRequest(kind: FileTransferKind.copy, :final sources) =>
      l10n.copyingItems(sources.length),
    FileTransferRequest(kind: FileTransferKind.move, :final sources) =>
      l10n.movingItems(sources.length),
    FileTrashRequest(:final paths) => l10n.trashingItems(paths.length),
    _ => l10n.undoing,
  };

  static String _doneLabel(
    AppLocalizations l10n,
    FileOperationRequest request,
    int count,
  ) => switch (request) {
    FileTransferRequest(kind: FileTransferKind.copy) => l10n.copiedItems(count),
    FileTransferRequest(kind: FileTransferKind.move) => l10n.movedItems(count),
    FileTrashRequest() => l10n.trashedItems(count),
    _ => l10n.undone,
  };
}

/// What went wrong, naming the entry it went wrong on.
String fileErrorMessage(AppLocalizations l10n, FileOperationError error) {
  final name = p.basename(error.path);
  return switch (error.kind) {
    FileErrorKind.notFound => l10n.fileErrorNotFound(name),
    FileErrorKind.permissionDenied => l10n.fileErrorPermissionDenied(name),
    FileErrorKind.alreadyExists => l10n.fileErrorAlreadyExists(name),
    FileErrorKind.noSpace => l10n.fileErrorNoSpace(name),
    FileErrorKind.readOnly => l10n.fileErrorReadOnly(name),
    FileErrorKind.intoItself => l10n.fileErrorIntoItself(name),
    FileErrorKind.invalidName => l10n.fileErrorInvalidName(error.path),
    FileErrorKind.cannotTrash => l10n.fileErrorCannotTrash(name),
    FileErrorKind.other => l10n.fileErrorOther(name, error.message),
  };
}
