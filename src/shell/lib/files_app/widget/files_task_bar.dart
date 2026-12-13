import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/files_app/model/files_task_labels.dart';
import 'package:shell/files_app/provider/files_tasks.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The bottom of a Files tile: its operations' conflicts, progress, failures
/// and undo, one row each, in the tile rather than in dialogs over it.
class FilesTaskBar extends ConsumerWidget {
  const FilesTaskBar({
    required this.windowId,
    this.onUndo,
    this.onPaste,
    super.key,
  });

  final ApplicationTileId windowId;

  /// Undoes the last operation, then selects what it brought back.
  final VoidCallback? onUndo;

  /// Pastes the clipboard into the folder shown, when it takes entries.
  final VoidCallback? onPaste;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(filesTasksProvider(windowId));
    final visible = [
      for (final task in state.tasks)
        if (_shows(task)) task,
    ];
    final clipboard = state.clipboard;
    return AnimatedSize(
      duration: const Duration(milliseconds: 150),
      alignment: Alignment.topCenter,
      child: visible.isEmpty && clipboard == null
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
                  if (clipboard != null)
                    _ClipboardRow(
                      key: ValueKey(('clipboard', clipboard.id)),
                      notice: clipboard,
                      onPaste: onPaste,
                      onClose: () => ref
                          .read(filesTasksProvider(windowId).notifier)
                          .dismissClipboard(),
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

/// Entries just copied or cut: said so, with Paste at hand.
class _ClipboardRow extends StatelessWidget {
  const _ClipboardRow({
    required this.notice,
    required this.onPaste,
    required this.onClose,
    super.key,
  });

  final FilesClipboardNotice notice;
  final VoidCallback? onPaste;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          ShellIcon(
            notice.cut ? MdiIcons.contentCut : MdiIcons.contentCopy,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              notice.cut
                  ? l10n.cutToClipboard(notice.count)
                  : l10n.copiedToClipboard(notice.count),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (onPaste != null)
            TextButton(
              onPressed: onPaste,
              child: Text(MaterialLocalizations.of(context).pasteButtonLabel),
            ),
          IconButton(
            tooltip: l10n.close,
            visualDensity: VisualDensity.compact,
            onPressed: onClose,
            icon: const ShellIcon(MdiIcons.close),
          ),
        ],
      ),
    );
  }
}

class _TaskRow extends HookConsumerWidget {
  const _TaskRow({
    required this.windowId,
    required this.task,
    required this.onUndo,
    super.key,
  });

  final ApplicationTileId windowId;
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
      case FilesTaskConfirming(:final count):
        return row(
          leading: ShellIcon(
            MdiIcons.alertOutline,
            color: theme.colorScheme.error,
          ),
          label: text(l10n.deleteForeverConfirm(count)),
          actions: [
            TextButton(
              onPressed: () => tasks.cancel(task.id),
              child: Text(l10n.cancel),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.error,
                foregroundColor: theme.colorScheme.onError,
              ),
              onPressed: () => tasks.confirm(task.id),
              child: Text(l10n.deleteForever),
            ),
          ],
        );
      case FilesTaskRunning(:final request, :final progress):
        return row(
          leading: const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          label: text(filesRunningLabel(l10n, request)),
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
          label: text(filesDoneLabel(l10n, request, count)),
          actions: [
            if (request is! FileUndoRequest && onUndo != null)
              TextButton(onPressed: onUndo, child: Text(l10n.undo)),
            close,
          ],
        );
    }
  }
}
