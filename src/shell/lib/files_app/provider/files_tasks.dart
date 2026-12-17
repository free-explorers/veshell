import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_operation_runner.dart';
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/file_explorer/provider/directory_listing.dart';
import 'package:shell/files_app/files_application.dart';
import 'package:shell/files_app/model/files_task_labels.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/window/model/window_id.serializable.dart';

part 'files_tasks.g.dart';

/// How long a finished operation stays in the tile's bar, its undo at hand.
const filesTaskDoneDuration = Duration(seconds: 5);

/// Runs file operations and checks transfers for conflicts.
class FileOperationService {
  const FileOperationService({
    this.run = runFileOperationOnIsolate,
    this.findConflicts = findTransferConflicts,
  });

  final FileOperationRunner run;
  final Future<List<FileConflict>> Function(FileTransferRequest request)
  findConflicts;
}

/// The file operations, on isolates of their own unless a test runs them in
/// place.
@Riverpod(keepAlive: true)
FileOperationService fileOperationService(Ref ref) =>
    const FileOperationService();

/// Tells about an operation that ended in a tile out of view: the
/// notification manager, unless a test listens instead.
@Riverpod(keepAlive: true)
void Function(ApplicationTileId windowId, String summary) filesTaskNotify(
  Ref ref,
) =>
    (windowId, summary) => ref
        .read(notificationManagerProvider.notifier)
        .notifyForTile(
          windowId,
          appId: FilesApplication.id,
          appName: ref.read(shellLocalizationsProvider).files,
          summary: summary,
        );

/// An operation long enough that the tab shows its progress, and that a
/// notification tells when it fails out of view.
bool isLongFileOperation(FileOperationRequest request) =>
    request is FileTransferRequest ||
    request is FileTrashRequest ||
    request is FileRestoreRequest ||
    request is FileDeleteForeverRequest;

/// An operation that shows for itself in the list, not in the tile's bar: a
/// new folder, a rename.
bool showsInFilesList(FileOperationRequest request) =>
    request is FileCreateFolderRequest || request is FileRenameRequest;

/// The progress a Files tile's tab shows: null when nothing long runs in it,
/// else its operations' share done, from 0 to 1, or null inside the record
/// while it is not measured yet.
({double? value})? filesTaskProgress(FilesTasksState state) {
  final running = [
    for (final task in state.tasks)
      if (task case FilesTaskRunning(
        :final request,
      ) when isLongFileOperation(request) || request is FileUndoRequest)
        task,
  ];
  if (running.isEmpty) {
    return null;
  }
  var done = 0;
  var total = 0;
  for (final task in running) {
    final progress = task.progress;
    if (progress == null) {
      return (value: null);
    }
    done += progress.totalBytes > 0 ? progress.doneBytes : progress.doneItems;
    total += progress.totalBytes > 0
        ? progress.totalBytes
        : progress.totalItems;
  }
  return (value: total > 0 ? (done / total).clamp(0, 1).toDouble() : null);
}

/// A file operation shown in a Files tile's bar.
sealed class FilesTask {
  const FilesTask({required this.id, required this.request});

  final int id;
  final FileOperationRequest request;
}

/// A transfer waiting for the user to resolve its [conflicts], one at a time
/// from the [index]th.
class FilesTaskResolving extends FilesTask {
  const FilesTaskResolving({
    required super.id,
    required FileTransferRequest super.request,
    required this.conflicts,
    this.index = 0,
    this.resolutions = const {},
  });

  final List<FileConflict> conflicts;
  final int index;
  final Map<String, FileConflictResolution> resolutions;

  FileConflict get conflict => conflicts[index];

  /// The conflicts after this one.
  int get remaining => conflicts.length - index - 1;
}

/// A deletion for good waiting for the user to confirm it: it cannot be
/// undone.
class FilesTaskConfirming extends FilesTask {
  const FilesTaskConfirming({
    required super.id,
    required FileDeleteForeverRequest super.request,
  });

  int get count => (request as FileDeleteForeverRequest).paths.length;
}

/// An operation under way.
class FilesTaskRunning extends FilesTask {
  const FilesTaskRunning({
    required super.id,
    required super.request,
    required this.job,
    this.progress,
  });

  final FileOperationJob job;
  final FileProgress? progress;
}

/// An operation that stopped on an [error].
class FilesTaskFailed extends FilesTask {
  const FilesTaskFailed({
    required super.id,
    required super.request,
    required this.error,
  });

  final FileOperationError error;
}

/// An operation done, [count] entries handled; shown for a moment, with its
/// undo.
class FilesTaskDone extends FilesTask {
  const FilesTaskDone({
    required super.id,
    required super.request,
    required this.count,
  });

  final int count;
}

/// Entries just put on the clipboard from a Files tile: [count] of them, by
/// Cut when [cut]. Its bar says so for a moment, ready to paste.
class FilesClipboardNotice {
  const FilesClipboardNotice({
    required this.id,
    required this.count,
    required this.cut,
  });

  final int id;
  final int count;
  final bool cut;
}

/// A Files tile's operations, and the record of the last one it can undo.
class FilesTasksState {
  const FilesTasksState({this.tasks = const [], this.undo, this.clipboard});

  final List<FilesTask> tasks;

  /// What the last operation changed, for Ctrl+Z.
  final List<FileChange>? undo;

  /// What was just copied or cut, while its bar tells.
  final FilesClipboardNotice? clipboard;

  /// This state with what is given changed: [undo] and [clipboard] return
  /// their new value, null to clear it.
  FilesTasksState copyWith({
    List<FilesTask>? tasks,
    List<FileChange>? Function()? undo,
    FilesClipboardNotice? Function()? clipboard,
  }) => FilesTasksState(
    tasks: tasks ?? this.tasks,
    undo: undo != null ? undo() : this.undo,
    clipboard: clipboard != null ? clipboard() : this.clipboard,
  );
}

/// The file operations started from a Files tile. They outlive the tile's
/// widgets: an operation goes on while its tile is closed, and its bar is
/// back when the tile reopens.
@Riverpod(keepAlive: true)
class FilesTasks extends _$FilesTasks {
  var _nextId = 0;
  final _resolutions = <int, Completer<Map<String, FileConflictResolution>?>>{};
  final _confirmations = <int, Completer<bool>>{};

  @override
  FilesTasksState build(ApplicationTileId windowId) => const FilesTasksState();

  /// Runs [request], first asking how to resolve a transfer's conflicts, and
  /// returns what it did: null when the user gave up on it before it started.
  ///
  /// The listings it changed are listed again.
  Future<FileOperationResult?> start(FileOperationRequest request) async {
    final id = _nextId++;
    // Only the last operation can be undone: the rows of the earlier ones go.
    _dropDone();
    // A paste takes over from the copy's notice.
    if (request is FileTransferRequest) {
      dismissClipboard();
    }
    var effective = request;
    if (request is FileDeleteForeverRequest) {
      final completer = Completer<bool>();
      _confirmations[id] = completer;
      _put(FilesTaskConfirming(id: id, request: request));
      final confirmed = await completer.future;
      _confirmations.remove(id);
      if (!confirmed) {
        _remove(id);
        return null;
      }
    }
    if (request is FileTransferRequest) {
      final conflicts = await ref
          .read(fileOperationServiceProvider)
          .findConflicts(request);
      if (conflicts.isNotEmpty) {
        final completer = Completer<Map<String, FileConflictResolution>?>();
        _resolutions[id] = completer;
        _put(
          FilesTaskResolving(id: id, request: request, conflicts: conflicts),
        );
        final resolutions = await completer.future;
        _resolutions.remove(id);
        if (resolutions == null) {
          _remove(id);
          return null;
        }
        effective = request.withResolutions(resolutions);
      }
    }

    final job = ref.read(fileOperationServiceProvider).run(effective);
    _put(FilesTaskRunning(id: id, request: effective, job: job));
    final progress = job.progress.listen((progress) {
      if (_task(id) case final FilesTaskRunning running) {
        _put(
          FilesTaskRunning(
            id: id,
            request: running.request,
            job: running.job,
            progress: progress,
          ),
        );
      }
    });
    final result = await job.result;
    // The job's own stream closes with it; no need to wait for the cancel.
    unawaited(progress.cancel());

    _refreshListings(effective, result);
    if (!ref.mounted) {
      return result;
    }
    if (effective is! FileUndoRequest && result.changes.isNotEmpty) {
      state = state.copyWith(undo: () => result.changes);
    }
    final l10n = ref.read(shellLocalizationsProvider);
    final notify = ref.read(filesTaskNotifyProvider);
    if (result.error case final error?) {
      _put(FilesTaskFailed(id: id, request: effective, error: error));
      if (isLongFileOperation(effective)) {
        notify(windowId, fileErrorMessage(l10n, error));
      }
    } else if (result.cancelled || showsInFilesList(effective)) {
      _remove(id);
    } else {
      final done = FilesTaskDone(
        id: id,
        request: effective,
        count: switch (effective) {
          FileTransferRequest(:final sources) => sources.length,
          FileTrashRequest(:final paths) => paths.length,
          FileRestoreRequest(:final paths) => paths.length,
          FileDeleteForeverRequest(:final paths) => paths.length,
          _ => result.changes.length,
        },
      );
      _put(done);
      if (isLongFileOperation(effective)) {
        notify(windowId, filesDoneLabel(l10n, effective, done.count));
      }
      Timer(filesTaskDoneDuration, () {
        if (ref.mounted && _task(id) is FilesTaskDone) {
          _remove(id);
        }
      });
    }
    return result;
  }

  /// Resolves the shown conflict of task [id]; with [applyToAll], every
  /// conflict left too.
  void resolve(
    int id,
    FileConflictResolution resolution, {
    bool applyToAll = false,
  }) {
    final task = _task(id);
    if (task is! FilesTaskResolving) {
      return;
    }
    final resolutions = {
      ...task.resolutions,
      for (final conflict in task.conflicts.skip(task.index))
        if (applyToAll || conflict == task.conflict)
          conflict.source: resolution,
    };
    if (applyToAll || task.remaining == 0) {
      _resolutions[id]?.complete(resolutions);
      return;
    }
    _put(
      FilesTaskResolving(
        id: id,
        request: task.request as FileTransferRequest,
        conflicts: task.conflicts,
        index: task.index + 1,
        resolutions: resolutions,
      ),
    );
  }

  /// Confirms the deletion for good of task [id].
  void confirm(int id) => _confirmations[id]?.complete(true);

  /// Gives up on task [id]: before it starts, nothing happens; under way, it
  /// stops at the next chunk, what is done staying undoable.
  void cancel(int id) {
    switch (_task(id)) {
      case FilesTaskResolving():
        _resolutions[id]?.complete(null);
      case FilesTaskConfirming():
        _confirmations[id]?.complete(false);
      case FilesTaskRunning(:final job):
        job.cancel();
      case _:
        _remove(id);
    }
  }

  /// Hides a finished or failed task.
  void dismiss(int id) {
    if (_task(id) case FilesTaskDone() || FilesTaskFailed()) {
      _remove(id);
    }
  }

  /// Tells, for a moment, that [count] entries were put on the clipboard (by
  /// Cut when [cut]), ready to paste.
  void noteClipboard(int count, {required bool cut}) {
    final notice = FilesClipboardNotice(id: _nextId++, count: count, cut: cut);
    state = state.copyWith(clipboard: () => notice);
    Timer(filesTaskDoneDuration, () {
      if (ref.mounted && state.clipboard?.id == notice.id) {
        dismissClipboard();
      }
    });
  }

  /// Hides the clipboard's notice.
  void dismissClipboard() {
    if (!ref.mounted || state.clipboard == null) {
      return;
    }
    state = state.copyWith(clipboard: () => null);
  }

  /// Undoes the last operation, once. Returns what the undo did, or null when
  /// there was nothing to undo.
  Future<FileOperationResult?> undo() async {
    final changes = state.undo;
    if (changes == null) {
      return null;
    }
    // Its undo is spent.
    state = state.copyWith(undo: () => null);
    return await start(FileUndoRequest(changes: changes));
  }

  void _dropDone() {
    if (!ref.mounted) {
      return;
    }
    state = state.copyWith(
      tasks: [
        for (final task in state.tasks)
          if (task is! FilesTaskDone) task,
      ],
    );
  }

  FilesTask? _task(int id) {
    for (final task in state.tasks) {
      if (task.id == id) {
        return task;
      }
    }
    return null;
  }

  void _put(FilesTask task) {
    if (!ref.mounted) {
      return;
    }
    final tasks = [...state.tasks];
    final index = tasks.indexWhere((existing) => existing.id == task.id);
    if (index < 0) {
      tasks.add(task);
    } else {
      tasks[index] = task;
    }
    state = state.copyWith(tasks: tasks);
  }

  void _remove(int id) {
    if (!ref.mounted) {
      return;
    }
    state = state.copyWith(
      tasks: [
        for (final task in state.tasks)
          if (task.id != id) task,
      ],
    );
  }

  /// Lists again the folders [request] changed, without waiting for the
  /// watcher's quiet time.
  void _refreshListings(
    FileOperationRequest request,
    FileOperationResult result,
  ) {
    final folders = <String>{
      if (request case FileTransferRequest(:final destination)) destination,
      if (request case FileCreateFolderRequest(:final directory)) directory,
      if (request case FileRestoreRequest(:final paths))
        for (final path in paths) p.dirname(path),
      if (request case FileDeleteForeverRequest(:final paths))
        for (final path in paths) p.dirname(path),
      for (final change in result.changes)
        ...switch (change) {
          FileCreated(:final path) => [p.dirname(path)],
          FileMoved(:final from, :final to) => [p.dirname(from), p.dirname(to)],
          FileTrashed(:final item) => [p.dirname(item.originalPath)],
          FileRestored(:final path) => [p.dirname(path)],
        },
    };
    if (!ref.mounted) {
      return;
    }
    for (final folder in folders) {
      ref.invalidate(directoryListingProvider(DirectoryPath(folder)));
    }
  }
}
