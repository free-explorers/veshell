import 'package:path/path.dart' as p;
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/l10n/l10n.dart';

/// What an operation under way is doing, for its row and notifications.
String filesRunningLabel(AppLocalizations l10n, FileOperationRequest request) =>
    switch (request) {
      FileTransferRequest(kind: FileTransferKind.copy, :final sources) =>
        l10n.copyingItems(sources.length),
      FileTransferRequest(kind: FileTransferKind.move, :final sources) =>
        l10n.movingItems(sources.length),
      FileTrashRequest(:final paths) => l10n.trashingItems(paths.length),
      FileRestoreRequest(:final paths) => l10n.restoringItems(paths.length),
      FileDeleteForeverRequest(:final paths) => l10n.deletingItems(
        paths.length,
      ),
      _ => l10n.undoing,
    };

/// What a finished operation did.
String filesDoneLabel(
  AppLocalizations l10n,
  FileOperationRequest request,
  int count,
) => switch (request) {
  FileTransferRequest(kind: FileTransferKind.copy) => l10n.copiedItems(count),
  FileTransferRequest(kind: FileTransferKind.move) => l10n.movedItems(count),
  FileTrashRequest() => l10n.trashedItems(count),
  FileRestoreRequest() => l10n.restoredItems(count),
  FileDeleteForeverRequest() => l10n.deletedItems(count),
  _ => l10n.undone,
};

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
