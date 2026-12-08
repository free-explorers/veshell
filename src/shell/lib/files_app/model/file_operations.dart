import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// The file operations of the Files application: plain data in, plain data
/// out, so they run on a background isolate (see `file_operation_runner`).
///
/// Every operation records the changes it made, in order, as [FileChange]s;
/// undoing it applies their inverses in reverse order. Nothing is ever deleted
/// for good: what an operation replaces goes to the trash, and so does what an
/// undo takes away.

/// Whether a transfer copies or moves its sources.
enum FileTransferKind { copy, move }

/// What a transfer does with a source whose name its destination already
/// holds.
enum FileConflictResolution {
  /// The existing entry goes to the trash, and the source takes its place.
  replace,

  /// The source lands under a free name, `name (2).ext`.
  keepBoth,

  /// The source is left where it is.
  skip,
}

/// What a file operation is asked to do.
sealed class FileOperationRequest {
  const FileOperationRequest();
}

/// Copies or moves [sources] into the [destination] folder.
class FileTransferRequest extends FileOperationRequest {
  const FileTransferRequest({
    required this.kind,
    required this.sources,
    required this.destination,
    this.resolutions = const {},
  });

  final FileTransferKind kind;
  final List<String> sources;
  final String destination;

  /// How each conflicting source is resolved, by source path; one left out
  /// keeps both.
  final Map<String, FileConflictResolution> resolutions;

  FileTransferRequest withResolutions(
    Map<String, FileConflictResolution> resolutions,
  ) => FileTransferRequest(
    kind: kind,
    sources: sources,
    destination: destination,
    resolutions: resolutions,
  );
}

/// Creates a folder named [name] in [directory], or `name (2)` when taken.
class FileCreateFolderRequest extends FileOperationRequest {
  const FileCreateFolderRequest({required this.directory, required this.name});

  final String directory;
  final String name;
}

/// Renames the entry at [path] to [name], in the same folder.
class FileRenameRequest extends FileOperationRequest {
  const FileRenameRequest({required this.path, required this.name});

  final String path;
  final String name;
}

/// Moves [paths] to the trash.
class FileTrashRequest extends FileOperationRequest {
  const FileTrashRequest({required this.paths});

  final List<String> paths;
}

/// Puts [paths], entries of a trash's `files/` directory, back where their
/// `.trashinfo` says they were.
class FileRestoreRequest extends FileOperationRequest {
  const FileRestoreRequest({required this.paths});

  final List<String> paths;
}

/// Deletes [paths] for good: only entries of a trash's `files/` directory,
/// with their `.trashinfo`. Nothing else is ever deleted.
class FileDeleteForeverRequest extends FileOperationRequest {
  const FileDeleteForeverRequest({required this.paths});

  final List<String> paths;
}

/// Undoes [changes], the record of an earlier operation.
class FileUndoRequest extends FileOperationRequest {
  const FileUndoRequest({required this.changes});

  final List<FileChange> changes;
}

/// One change an operation made to the filesystem.
sealed class FileChange {
  const FileChange();
}

/// The entry at [path] was created (a copy, a new folder).
class FileCreated extends FileChange {
  const FileCreated(this.path);

  final String path;
}

/// The entry at [from] now lives at [to] (a move, a rename).
class FileMoved extends FileChange {
  const FileMoved({required this.from, required this.to});

  final String from;
  final String to;
}

/// An entry went to the trash.
class FileTrashed extends FileChange {
  const FileTrashed(this.item);

  final TrashedFile item;
}

/// An entry came back from the trash, to [path].
class FileRestored extends FileChange {
  const FileRestored(this.path);

  final String path;
}

/// An entry in a trash directory, as the freedesktop trash specification
/// lays it out: its content under `files/`, its `.trashinfo` under `info/`.
class TrashedFile {
  const TrashedFile({
    required this.originalPath,
    required this.filesPath,
    required this.infoPath,
  });

  final String originalPath;
  final String filesPath;
  final String infoPath;
}

/// A transfer source whose name the destination already holds.
class FileConflict {
  const FileConflict({
    required this.source,
    required this.existing,
    required this.isDirectory,
  });

  final String source;
  final String existing;

  /// Whether the existing entry is a folder.
  final bool isDirectory;
}

/// Why an operation stopped.
enum FileErrorKind {
  notFound,
  permissionDenied,
  alreadyExists,
  noSpace,
  readOnly,
  intoItself,
  invalidName,
  cannotTrash,
  other,
}

/// An operation's failure on [path].
class FileOperationError {
  const FileOperationError({
    required this.kind,
    required this.path,
    this.message = '',
  });

  final FileErrorKind kind;
  final String path;

  /// The system's own message, for [FileErrorKind.other].
  final String message;

  @override
  String toString() => 'FileOperationError($kind, $path, $message)';
}

/// What an operation did: its [changes], even when it stopped half-way on an
/// [error] or was [cancelled], so that part can be undone too.
class FileOperationResult {
  const FileOperationResult({
    required this.changes,
    this.error,
    this.cancelled = false,
  });

  final List<FileChange> changes;
  final FileOperationError? error;
  final bool cancelled;

  /// The entries the operation left in place of its sources: what to select
  /// once it is done.
  List<String> get landedPaths => [
    for (final change in changes)
      switch (change) {
        FileCreated(:final path) => path,
        FileMoved(:final to) => to,
        FileRestored(:final path) => path,
        FileTrashed() => null,
      },
  ].nonNulls.toList();
}

/// How far an operation is.
class FileProgress {
  const FileProgress({
    required this.doneBytes,
    required this.totalBytes,
    required this.doneItems,
    required this.totalItems,
  });

  final int doneBytes;
  final int totalBytes;
  final int doneItems;
  final int totalItems;

  /// From 0 to 1, by bytes when there are any to copy.
  double get fraction => totalBytes > 0
      ? (doneBytes / totalBytes).clamp(0, 1)
      : totalItems > 0
      ? (doneItems / totalItems).clamp(0, 1)
      : 0;
}

/// The home trash of [environment]: `$XDG_DATA_HOME/Trash`, holding `files/`
/// and `info/`.
String homeTrashOf(Map<String, String> environment) {
  final dataHome = switch (environment['XDG_DATA_HOME']) {
    final String path when path.isNotEmpty && p.isAbsolute(path) => path,
    _ => p.join(environment['HOME'] ?? '/', '.local', 'share'),
  };
  return p.join(dataHome, 'Trash');
}

/// Where an operation finds the trash and the mounts.
class FileOperationEnvironment {
  const FileOperationEnvironment({
    required this.homeTrash,
    required this.userId,
    this.mountInfoPath = '/proc/self/mountinfo',
  });

  /// The environment of the running user: `$XDG_DATA_HOME/Trash`.
  factory FileOperationEnvironment.current() {
    return FileOperationEnvironment(
      homeTrash: homeTrashOf(Platform.environment),
      userId: _getuid(),
    );
  }

  /// The home trash directory, holding `files/` and `info/`.
  final String homeTrash;
  final int userId;
  final String mountInfoPath;
}

int _getuid() => DynamicLibrary.process()
    .lookupFunction<Uint32 Function(), int Function()>('getuid')();

/// Thrown inside an operation to stop it; never leaves this file.
class _Stop implements Exception {
  const _Stop(this.error);

  final FileOperationError? error;
}

const _enoent = 2;
const _eperm = 1;
const _eacces = 13;
const _eexist = 17;
const _exdev = 18;
const _enotempty = 39;
const _enospc = 28;
const _erofs = 30;

FileOperationError _errorFor(String path, Object error) {
  if (error is _Stop && error.error != null) {
    return error.error!;
  }
  final osError = switch (error) {
    FileSystemException(:final osError) => osError,
    OSError() => error,
    _ => null,
  };
  final kind = switch (osError?.errorCode) {
    _enoent => FileErrorKind.notFound,
    _eperm || _eacces => FileErrorKind.permissionDenied,
    _eexist || _enotempty => FileErrorKind.alreadyExists,
    _enospc => FileErrorKind.noSpace,
    _erofs => FileErrorKind.readOnly,
    _ => FileErrorKind.other,
  };
  return FileOperationError(
    kind: kind,
    path: path,
    message: osError?.message ?? error.toString(),
  );
}

/// Whether [name] can name an entry: not empty, no `/`, not `.` or `..`.
bool isValidFileName(String name) =>
    name.isNotEmpty && !name.contains('/') && name != '.' && name != '..';

/// A free name for [name] in [directory]: [name] itself, else `name (2).ext`,
/// `name (3).ext`... A name already numbered keeps counting from its number.
/// A folder's name has no extension.
String uniqueChildName(
  String directory,
  String name, {
  required bool isDirectory,
}) {
  bool taken(String candidate) =>
      FileSystemEntity.typeSync(
        p.join(directory, candidate),
        followLinks: false,
      ) !=
      FileSystemEntityType.notFound;
  if (!taken(name)) {
    return name;
  }
  // `.bashrc` is all stem; `archive.tar.gz` keeps `.gz` only.
  final dot = isDirectory ? -1 : name.lastIndexOf('.');
  final hasExtension = dot > 0;
  var stem = hasExtension ? name.substring(0, dot) : name;
  final extension = hasExtension ? name.substring(dot) : '';
  var number = 2;
  final numbered = RegExp(r'^(.*) \((\d+)\)$').firstMatch(stem);
  if (numbered != null) {
    stem = numbered.group(1)!;
    number = int.parse(numbered.group(2)!) + 1;
  }
  while (true) {
    final candidate = '$stem ($number)$extension';
    if (!taken(candidate)) {
      return candidate;
    }
    number++;
  }
}

/// The sources of [request] whose names its destination already holds. A
/// source copied into its own folder is not one: it is kept as a copy.
Future<List<FileConflict>> findTransferConflicts(
  FileTransferRequest request,
) async {
  final conflicts = <FileConflict>[];
  for (final source in request.sources) {
    final target = p.join(request.destination, p.basename(source));
    if (p.equals(target, source)) {
      continue;
    }
    final type = await FileSystemEntity.type(target, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      conflicts.add(
        FileConflict(
          source: source,
          existing: target,
          isDirectory: type == FileSystemEntityType.directory,
        ),
      );
    }
  }
  return conflicts;
}

/// Performs [request] in this isolate, reporting [onProgress] as it goes and
/// stopping between chunks once [isCancelled] says so.
Future<FileOperationResult> performFileOperation(
  FileOperationRequest request, {
  required FileOperationEnvironment environment,
  void Function(FileProgress progress)? onProgress,
  bool Function()? isCancelled,
}) {
  final operation = _Operation(
    environment: environment,
    onProgress: onProgress,
    isCancelled: isCancelled ?? () => false,
  );
  return operation.run(request);
}

class _Operation {
  _Operation({
    required this.environment,
    required this.onProgress,
    required this.isCancelled,
  });

  final FileOperationEnvironment environment;
  final void Function(FileProgress progress)? onProgress;
  final bool Function() isCancelled;

  final changes = <FileChange>[];
  var _doneBytes = 0;
  var _totalBytes = 0;
  var _doneItems = 0;
  var _totalItems = 0;
  final _reportClock = Stopwatch()..start();

  Future<FileOperationResult> run(FileOperationRequest request) async {
    try {
      switch (request) {
        case FileTransferRequest():
          await _transfer(request);
        case FileCreateFolderRequest():
          await _createFolder(request);
        case FileRenameRequest():
          await _rename(request);
        case FileTrashRequest():
          await _trashAll(request.paths);
        case FileRestoreRequest():
          await _restoreAll(request.paths);
        case FileDeleteForeverRequest():
          await _deleteForever(request.paths);
        case FileUndoRequest():
          await _undo(request.changes);
      }
    } on _Stop catch (stop) {
      return FileOperationResult(
        changes: List.unmodifiable(changes),
        error: stop.error,
        cancelled: stop.error == null,
      );
    }
    _report(force: true);
    return FileOperationResult(changes: List.unmodifiable(changes));
  }

  void _report({bool force = false}) {
    final onProgress = this.onProgress;
    if (onProgress == null) {
      return;
    }
    // A few reports a second are enough for a progress bar.
    if (!force && _reportClock.elapsedMilliseconds < 80) {
      return;
    }
    _reportClock.reset();
    onProgress(
      FileProgress(
        doneBytes: _doneBytes,
        totalBytes: _totalBytes,
        doneItems: _doneItems,
        totalItems: _totalItems,
      ),
    );
  }

  /// Gives the isolate a turn (a cancel message is read then), and stops
  /// when cancelled.
  Future<void> _checkpoint() async {
    await Future<void>.delayed(Duration.zero);
    if (isCancelled()) {
      throw const _Stop(null);
    }
  }

  Never _fail(FileErrorKind kind, String path) =>
      throw _Stop(FileOperationError(kind: kind, path: path));

  Future<T> _guard<T>(String path, Future<T> Function() action) async {
    try {
      return await action();
    } on _Stop {
      rethrow;
    } on Object catch (error) {
      throw _Stop(_errorFor(path, error));
    }
  }

  /// Whether [stop] is [target] found taken: created by someone else
  /// between the check and the copy.
  static bool _isTaken(_Stop stop, String target) =>
      stop.error?.kind == FileErrorKind.alreadyExists &&
      p.equals(stop.error!.path, target);

  // ---- Transfers ----

  Future<void> _transfer(FileTransferRequest request) async {
    final destination = p.normalize(request.destination);
    _totalItems = request.sources.length;
    for (final source in request.sources) {
      _totalBytes += await _sizeOf(source);
    }
    _report(force: true);

    for (final rawSource in request.sources) {
      await _checkpoint();
      final source = p.normalize(rawSource);
      final type = await FileSystemEntity.type(source, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        _fail(FileErrorKind.notFound, source);
      }
      final isDirectory = type == FileSystemEntityType.directory;
      if (isDirectory &&
          (p.equals(source, destination) || p.isWithin(source, destination))) {
        _fail(FileErrorKind.intoItself, source);
      }
      final size = await _sizeOf(source);
      var name = p.basename(source);
      var target = p.join(destination, name);

      if (p.equals(target, source)) {
        if (request.kind == FileTransferKind.move) {
          // Moved where it already is.
          _doneBytes += size;
          _doneItems++;
          continue;
        }
        name = uniqueChildName(destination, name, isDirectory: isDirectory);
        target = p.join(destination, name);
      } else if (await FileSystemEntity.type(target, followLinks: false) !=
          FileSystemEntityType.notFound) {
        switch (request.resolutions[rawSource] ??
            FileConflictResolution.keepBoth) {
          case FileConflictResolution.skip:
            _doneBytes += size;
            _doneItems++;
            continue;
          case FileConflictResolution.keepBoth:
            name = uniqueChildName(destination, name, isDirectory: isDirectory);
            target = p.join(destination, name);
          case FileConflictResolution.replace:
            // The folder holding the source is never replaced by it: the
            // source would go to the trash with it.
            if (p.isWithin(target, source)) {
              _fail(FileErrorKind.alreadyExists, target);
            }
            await _trashOne(target);
        }
      }

      switch (request.kind) {
        case FileTransferKind.copy:
          await _copyTopLevel(source, target);
        case FileTransferKind.move:
          await _moveTopLevel(source, target, size);
      }
      _doneItems++;
      _report();
    }
  }

  /// Copies [source] to [target], which is recorded as created first, so a
  /// copy stopped half-way can be undone. A cancelled copy removes its own
  /// unfinished entry.
  Future<void> _copyTopLevel(String source, String target) async {
    changes.add(FileCreated(target));
    try {
      await _copyEntity(source, target);
    } on _Stop catch (stop) {
      // A target taken meanwhile is someone else's: not ours to undo.
      if (stop.error == null || _isTaken(stop, target)) {
        changes.removeLast();
      }
      if (stop.error == null) {
        await _deleteQuietly(target);
      }
      rethrow;
    }
  }

  Future<void> _moveTopLevel(String source, String target, int size) async {
    final moved = await _renameAcrossDevices(source, target);
    changes.add(FileMoved(from: source, to: target));
    if (moved) {
      _doneBytes += size;
    }
  }

  /// Renames [from] to [to]; on another filesystem, copies then deletes the
  /// original. Returns whether a plain rename did it (no bytes copied).
  Future<bool> _renameAcrossDevices(String from, String to) async {
    try {
      await _renameEntity(from, to);
      return true;
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode != _exdev) {
        throw _Stop(_errorFor(from, error));
      }
    }
    try {
      await _copyEntity(from, to);
    } on _Stop catch (stop) {
      // Only the copy's own unfinished entry: a target taken meanwhile is
      // someone else's.
      if (!_isTaken(stop, to)) {
        await _deleteQuietly(to);
      }
      rethrow;
    }
    await _guard(from, () => _deleteEntity(from));
    return false;
  }

  Future<void> _copyEntity(String source, String target) async {
    await _checkpoint();
    final type = await FileSystemEntity.type(source, followLinks: false);
    switch (type) {
      case FileSystemEntityType.directory:
        final stat = await FileStat.stat(source);
        await _guard(target, () async {
          if (await FileSystemEntity.type(target, followLinks: false) !=
              FileSystemEntityType.notFound) {
            _fail(FileErrorKind.alreadyExists, target);
          }
          await Directory(target).create();
        });
        final children = await _guard(
          source,
          () => Directory(source).list(followLinks: false).toList(),
        );
        for (final child in children) {
          await _copyEntity(child.path, p.join(target, p.basename(child.path)));
        }
        _chmod(target, stat.mode);
      case FileSystemEntityType.link:
        final link = await _guard(source, () => Link(source).target());
        await _guard(target, () => Link(target).create(link));
      case FileSystemEntityType.notFound:
        _fail(FileErrorKind.notFound, source);
      default:
        await _copyFile(source, target);
    }
  }

  Future<void> _copyFile(String source, String target) async {
    final stat = await _guard(source, () => FileStat.stat(source));
    final input = await _guard(source, () => File(source).open());
    try {
      // Outside the cleanup below: a target that exists is not this copy's
      // to delete.
      await _guard(target, () => File(target).create(exclusive: true));
    } on _Stop {
      await input.close();
      rethrow;
    }
    RandomAccessFile? output;
    try {
      output = await _guard(
        target,
        () => File(target).open(mode: FileMode.writeOnly),
      );
      while (true) {
        final chunk = await _guard(source, () => input.read(1 << 20));
        if (chunk.isEmpty) {
          break;
        }
        await _guard(target, () => output!.writeFrom(chunk));
        _doneBytes += chunk.length;
        _report();
        await _checkpoint();
      }
      await _guard(target, () => output!.close());
      output = null;
    } on _Stop {
      await output?.close();
      await _deleteQuietly(target);
      rethrow;
    } finally {
      await input.close();
    }
    _chmod(target, stat.mode);
    try {
      await File(target).setLastModified(stat.modified);
    } on FileSystemException {
      // The time is a courtesy; the copy is done.
    }
  }

  Future<int> _sizeOf(String path) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    switch (type) {
      case FileSystemEntityType.file:
        return (await FileStat.stat(path)).size;
      case FileSystemEntityType.directory:
        var size = 0;
        try {
          await for (final entity in Directory(
            path,
          ).list(recursive: true, followLinks: false)) {
            if (entity is File) {
              size += (await entity.stat()).size;
            }
          }
        } on FileSystemException {
          // Unreadable parts are counted as empty; the copy reports them.
        }
        return size;
      default:
        return 0;
    }
  }

  // ---- Create and rename ----

  Future<void> _createFolder(FileCreateFolderRequest request) async {
    if (!isValidFileName(request.name)) {
      _fail(FileErrorKind.invalidName, request.name);
    }
    final name = uniqueChildName(
      request.directory,
      request.name,
      isDirectory: true,
    );
    final path = p.join(request.directory, name);
    await _guard(path, () => Directory(path).create());
    changes.add(FileCreated(path));
  }

  Future<void> _rename(FileRenameRequest request) async {
    if (!isValidFileName(request.name)) {
      _fail(FileErrorKind.invalidName, request.name);
    }
    final from = p.normalize(request.path);
    final to = p.join(p.dirname(from), request.name);
    if (p.equals(from, to)) {
      return;
    }
    // A rename never replaces: `rename(2)` would, silently. Only a change of
    // case alone may find "itself" on a case-insensitive filesystem.
    if (await FileSystemEntity.type(to, followLinks: false) !=
            FileSystemEntityType.notFound &&
        from.toLowerCase() != to.toLowerCase()) {
      _fail(FileErrorKind.alreadyExists, to);
    }
    await _guard(from, () => _renameEntity(from, to));
    changes.add(FileMoved(from: from, to: to));
  }

  // ---- Trash ----

  Future<void> _trashAll(List<String> paths) async {
    _totalItems = paths.length;
    for (final path in paths) {
      await _checkpoint();
      await _trashOne(p.normalize(path));
      _doneItems++;
      _report();
    }
  }

  Future<void> _trashOne(String path) async {
    if (await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      _fail(FileErrorKind.notFound, path);
    }
    try {
      changes.add(FileTrashed(await _trashInto(environment.homeTrash, path)));
      return;
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode != _exdev) {
        throw _Stop(_errorFor(path, error));
      }
    }
    // On another filesystem than the home trash: its own top directory's
    // trash, which a rename reaches.
    try {
      final top = mountPointOf(
        path,
        await File(environment.mountInfoPath).readAsString(),
      );
      final root = await topDirectoryTrash(top, environment.userId);
      changes.add(FileTrashed(await _trashInto(root, path, topDirectory: top)));
    } on Object catch (error) {
      if (error is _Stop) {
        rethrow;
      }
      _fail(FileErrorKind.cannotTrash, path);
    }
  }

  // ---- Restore and delete ----

  Future<void> _restoreAll(List<String> paths) async {
    _totalItems = paths.length;
    for (final raw in paths) {
      await _checkpoint();
      final path = p.normalize(raw);
      final info = trashInfoPathOf(path);
      if (info == null) {
        _fail(FileErrorKind.other, path);
      }
      final original = await _guard(
        path,
        () async => originalPathOfTrashInfo(
          await File(info).readAsString(),
          trashRoot: p.dirname(p.dirname(path)),
        ),
      );
      if (original == null) {
        _fail(FileErrorKind.other, path);
      }
      final back = await _freePathFor(original);
      await _guard(
        back,
        () => Directory(p.dirname(back)).create(recursive: true),
      );
      await _renameAcrossDevices(path, back);
      await _guard(info, () => File(info).delete());
      changes.add(FileRestored(back));
      _doneItems++;
      _report();
    }
  }

  Future<void> _deleteForever(List<String> paths) async {
    _totalItems = paths.length;
    for (final raw in paths) {
      await _checkpoint();
      final path = p.normalize(raw);
      final info = trashInfoPathOf(path);
      if (info == null) {
        // Only what is in a trash is ever deleted.
        _fail(FileErrorKind.permissionDenied, path);
      }
      await _guard(path, () => _deleteEntity(path));
      try {
        await File(info).delete();
      } on FileSystemException {
        // An entry without its info is gone all the same.
      }
      _doneItems++;
      _report();
    }
  }

  // ---- Undo ----

  Future<void> _undo(List<FileChange> changes) async {
    _totalItems = changes.length;
    for (final change in changes.reversed) {
      await _checkpoint();
      switch (change) {
        case FileCreated(:final path):
          // Gone already (the user removed it): nothing to undo.
          if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.notFound) {
            await _trashOne(path);
          }
        case FileMoved(:final from, :final to):
          final back = await _freePathFor(from);
          await _renameAcrossDevices(to, back);
          this.changes.add(FileMoved(from: to, to: back));
        case FileTrashed(:final item):
          final back = await _freePathFor(item.originalPath);
          await _guard(item.filesPath, () async {
            await _renameAcrossDevices(item.filesPath, back);
            await File(item.infoPath).delete();
          });
          this.changes.add(FileMoved(from: item.filesPath, to: back));
        case FileRestored(:final path):
          if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.notFound) {
            await _trashOne(path);
          }
      }
      _doneItems++;
      _report();
    }
  }

  /// [path], or a free name next to it when it is taken again.
  Future<String> _freePathFor(String path) async {
    if (await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return path;
    }
    return p.join(
      p.dirname(path),
      uniqueChildName(p.dirname(path), p.basename(path), isDirectory: false),
    );
  }
}

/// Moves [path] into the trash at [root], writing its `.trashinfo` first, as
/// the freedesktop trash specification asks. In a top directory's trash, the
/// recorded path is relative to [topDirectory].
Future<TrashedFile> _trashInto(
  String root,
  String path, {
  String? topDirectory,
}) async {
  final files = p.join(root, 'files');
  final info = p.join(root, 'info');
  await Directory(files).create(recursive: true);
  await Directory(info).create(recursive: true);
  final base = p.basename(path);
  final recorded = topDirectory == null
      ? path
      : p.relative(path, from: topDirectory);
  for (var number = 1; ; number++) {
    final name = number == 1 ? base : '$base.$number';
    final infoFile = File(p.join(info, '$name.trashinfo'));
    try {
      await infoFile.create(exclusive: true);
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode == _eexist) {
        continue;
      }
      rethrow;
    }
    final target = p.join(files, name);
    if (await FileSystemEntity.type(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      // A stray entry without its info: leave it and pick another name.
      await infoFile.delete();
      continue;
    }
    await infoFile.writeAsString(
      trashInfo(recorded, DateTime.now()),
      flush: true,
    );
    try {
      await _renameEntity(path, target);
    } on Object {
      await infoFile.delete();
      rethrow;
    }
    return TrashedFile(
      originalPath: path,
      filesPath: target,
      infoPath: infoFile.path,
    );
  }
}

/// The `.trashinfo` of [path] when it is an entry of a trash's `files/`
/// directory (a sibling `info/` beside it), else null.
String? trashInfoPathOf(String path) {
  final files = p.dirname(path);
  if (p.basename(files) != 'files') {
    return null;
  }
  final root = p.dirname(files);
  final isTrash =
      p.basename(root) == 'Trash' ||
      p.basename(root).startsWith('.Trash-') ||
      p.basename(p.dirname(root)) == '.Trash';
  if (!isTrash) {
    return null;
  }
  return p.join(root, 'info', '${p.basename(path)}.trashinfo');
}

/// Where a trashed entry came from, from its `.trashinfo` [content]: an
/// absolute path, or one relative to the top directory of the trash at
/// [trashRoot] (`/mnt/disk/.Trash-1000` → `/mnt/disk`).
String? originalPathOfTrashInfo(String content, {required String trashRoot}) {
  for (final line in content.split('\n')) {
    if (!line.startsWith('Path=')) {
      continue;
    }
    final String decoded;
    try {
      decoded = Uri.decodeComponent(line.substring(5).trim());
      // A malformed percent escape is an ArgumentError.
      // ignore: avoid_catching_errors
    } on ArgumentError {
      return null;
    }
    if (decoded.isEmpty) {
      return null;
    }
    if (p.isAbsolute(decoded)) {
      return decoded;
    }
    // `.Trash-<uid>` or `.Trash/<uid>` at the top directory.
    final top = p.basename(trashRoot).startsWith('.Trash-')
        ? p.dirname(trashRoot)
        : p.dirname(p.dirname(trashRoot));
    return p.normalize(p.join(top, decoded));
  }
  return null;
}

/// A `.trashinfo` file's content: the path URL-escaped, the deletion time in
/// local time without a zone.
String trashInfo(String path, DateTime deletedAt) {
  final escaped = path.split('/').map(Uri.encodeComponent).join('/');
  String two(int value) => value.toString().padLeft(2, '0');
  final date =
      '${deletedAt.year.toString().padLeft(4, '0')}-${two(deletedAt.month)}-'
      '${two(deletedAt.day)}T${two(deletedAt.hour)}:${two(deletedAt.minute)}:'
      '${two(deletedAt.second)}';
  return '[Trash Info]\nPath=$escaped\nDeletionDate=$date\n';
}

/// The mount point [path] lies on, from a `/proc/self/mountinfo` listing:
/// the longest mount point containing it.
String mountPointOf(String path, String mountInfo) {
  var best = '/';
  for (final line in mountInfo.split('\n')) {
    final fields = line.split(' ');
    if (fields.length < 5) {
      continue;
    }
    // Spaces, tabs, newlines and backslashes are octal escapes there.
    final mountPoint = fields[4].replaceAllMapped(
      RegExp(r'\\([0-7]{3})'),
      (match) => String.fromCharCode(int.parse(match.group(1)!, radix: 8)),
    );
    final contains = mountPoint == '/' || p.isWithin(mountPoint, path);
    if ((contains || p.equals(mountPoint, path)) &&
        mountPoint.length > best.length) {
      best = mountPoint;
    }
  }
  return best;
}

/// The trash of the top directory [top] for user [userId]: the shared
/// `.Trash/<uid>` when the administrator made `.Trash` (a real, sticky
/// directory), else the user's own `.Trash-<uid>`.
Future<String> topDirectoryTrash(String top, int userId) async {
  final shared = p.join(top, '.Trash');
  if (await FileSystemEntity.type(shared, followLinks: false) ==
      FileSystemEntityType.directory) {
    const sticky = 0x200;
    if ((await FileStat.stat(shared)).mode & sticky != 0) {
      final own = p.join(shared, '$userId');
      try {
        await Directory(own).create();
        return own;
      } on FileSystemException {
        // Not writable: fall back to the user's own top directory trash.
      }
    }
  }
  final own = p.join(top, '.Trash-$userId');
  await Directory(own).create();
  return own;
}

Future<void> _renameEntity(String from, String to) async {
  switch (await FileSystemEntity.type(from, followLinks: false)) {
    case FileSystemEntityType.directory:
      // A directory renamed onto an empty one would replace it.
      if (await FileSystemEntity.type(to, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw FileSystemException(
          'Already exists',
          to,
          const OSError('File exists', _eexist),
        );
      }
      await Directory(from).rename(to);
    case FileSystemEntityType.link:
      await Link(from).rename(to);
    case FileSystemEntityType.notFound:
      throw FileSystemException(
        'Not found',
        from,
        const OSError('No such file or directory', _enoent),
      );
    default:
      await File(from).rename(to);
  }
}

Future<void> _deleteEntity(String path) async {
  switch (await FileSystemEntity.type(path, followLinks: false)) {
    case FileSystemEntityType.directory:
      await Directory(path).delete(recursive: true);
    case FileSystemEntityType.link:
      await Link(path).delete();
    case FileSystemEntityType.notFound:
      return;
    default:
      await File(path).delete();
  }
}

Future<void> _deleteQuietly(String path) async {
  try {
    await _deleteEntity(path);
  } on FileSystemException {
    // Best effort: what is left is reported by the operation's own error.
  }
}

/// Gives [path] the permission bits of [mode], as the copied entry had them.
void _chmod(String path, int mode) {
  final chmod = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Uint32),
        int Function(Pointer<Utf8>, int)
      >('chmod');
  using((arena) => chmod(path.toNativeUtf8(allocator: arena), mode & 0xfff));
}
