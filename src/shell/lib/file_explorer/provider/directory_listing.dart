import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';

part 'directory_listing.g.dart';

/// Lists one directory, and lists it again when it changes.
///
/// The provider is auto-disposed when the pane navigates away, so a slow
/// directory never delays the next one. Entries that cannot be stat'ed (a
/// broken symlink, a file removed mid-listing) are skipped rather than failing
/// the whole directory.
///
/// While the listing is in use, the directory is watched (inotify): a change
/// made by the shell or by any other program lists it again, after a short
/// quiet time so a burst of changes (a copy, an extraction) lists it once.
@riverpod
Future<List<FileEntry>> directoryListing(Ref ref, DirectoryPath path) async {
  _watchForChanges(ref, path);
  final entityList = await Directory(path.path).list().toList();
  final entryList = <FileEntry>[];
  for (final entity in entityList) {
    final FileStat stat;
    try {
      // Asynchronous on purpose: stat'ing every entry synchronously would block
      // the shell's frame on large directories.
      // ignore: avoid_slow_async_io
      stat = await entity.stat();
    } on FileSystemException {
      continue;
    }
    final isDirectory = stat.type == FileSystemEntityType.directory;
    entryList.add(
      FileEntry(
        name: p.basename(entity.path),
        path: DirectoryPath(entity.path),
        isDirectory: isDirectory,
        size: isDirectory ? 0 : stat.size,
        modified: stat.modified,
      ),
    );
  }
  return entryList;
}

/// Quiet time after the last change before a watched directory is listed
/// again.
const _relistDelay = Duration(milliseconds: 300);

void _watchForChanges(Ref ref, DirectoryPath path) {
  Timer? relist;
  StreamSubscription<FileSystemEvent>? subscription;
  try {
    subscription = Directory(path.path).watch().listen(
      (_) {
        relist?.cancel();
        relist = Timer(_relistDelay, ref.invalidateSelf);
      },
      // Not watchable any more (removed, unmounted): the listing stays as it
      // is, and a retry lists it again.
      onError: (Object _) {},
    );
  } on FileSystemException {
    // Not watchable (missing, permissions): listing reports the error.
  }
  ref.onDispose(() {
    relist?.cancel();
    unawaited(subscription?.cancel());
  });
}
