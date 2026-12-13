import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shell/file_explorer/model/file_operation_runner.dart';
import 'package:shell/file_explorer/model/file_operations.dart';

void main() {
  late Directory root;
  late String home;
  late FileOperationEnvironment environment;

  String path(String relative) => p.join(home, relative);

  void write(String relative, [String content = 'x']) {
    File(path(relative))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  String read(String relative) => File(path(relative)).readAsStringSync();

  bool exists(String relative) =>
      FileSystemEntity.typeSync(path(relative), followLinks: false) !=
      FileSystemEntityType.notFound;

  List<String> trashed() => Directory(
    p.join(environment.homeTrash, 'files'),
  ).listSync().map((entity) => p.basename(entity.path)).toList()..sort();

  Future<FileOperationResult> run(FileOperationRequest request) =>
      performFileOperation(request, environment: environment);

  setUp(() {
    root = Directory.systemTemp.createTempSync('veshell_file_operations_');
    home = p.join(root.path, 'home');
    Directory(home).createSync();
    environment = FileOperationEnvironment(
      homeTrash: p.join(root.path, 'Trash'),
      userId: 1000,
    );
  });

  tearDown(() => root.deleteSync(recursive: true));

  group('uniqueChildName', () {
    test('numbers a taken name before its extension', () {
      write('report.txt');
      write('notes');
      Directory(path('my.folder')).createSync();

      expect(uniqueChildName(home, 'free.txt', isDirectory: false), 'free.txt');
      expect(
        uniqueChildName(home, 'report.txt', isDirectory: false),
        'report (2).txt',
      );
      expect(uniqueChildName(home, 'notes', isDirectory: false), 'notes (2)');
      expect(
        uniqueChildName(home, 'my.folder', isDirectory: true),
        'my.folder (2)',
      );
    });

    test('keeps counting from a numbered name', () {
      write('report (2).txt');
      write('report (3).txt');
      write('.bashrc');

      expect(
        uniqueChildName(home, 'report (2).txt', isDirectory: false),
        'report (4).txt',
      );
      expect(
        uniqueChildName(home, '.bashrc', isDirectory: false),
        '.bashrc (2)',
      );
    });
  });

  group('copy', () {
    test('copies files and trees, keeping permissions and links', () async {
      write('src/a.txt', 'alpha');
      write('src/tree/deep/b.txt', 'beta');
      Process.runSync('chmod', ['755', path('src/a.txt')]);
      Link(path('src/tree/link')).createSync('deep/b.txt');
      Directory(path('dst')).createSync();

      final result = await run(
        FileTransferRequest(
          kind: FileTransferKind.copy,
          sources: [path('src/a.txt'), path('src/tree')],
          destination: path('dst'),
        ),
      );

      expect(result.error, isNull);
      expect(read('dst/a.txt'), 'alpha');
      expect(read('dst/tree/deep/b.txt'), 'beta');
      expect(Link(path('dst/tree/link')).targetSync(), 'deep/b.txt');
      expect(
        File(path('dst/a.txt')).statSync().modeString(),
        File(path('src/a.txt')).statSync().modeString(),
      );
      expect(result.landedPaths, [path('dst/a.txt'), path('dst/tree')]);
      // The sources stay.
      expect(read('src/a.txt'), 'alpha');
    });

    test('a copy into its own folder keeps both', () async {
      write('a.txt', 'alpha');

      final result = await run(
        FileTransferRequest(
          kind: FileTransferKind.copy,
          sources: [path('a.txt')],
          destination: home,
        ),
      );

      expect(result.landedPaths, [path('a (2).txt')]);
      expect(read('a (2).txt'), 'alpha');
    });

    test('a folder cannot be copied into itself', () async {
      write('tree/a.txt');

      final result = await run(
        FileTransferRequest(
          kind: FileTransferKind.copy,
          sources: [path('tree')],
          destination: path('tree/inner'),
        ),
      );

      expect(result.error?.kind, FileErrorKind.intoItself);
      expect(result.changes, isEmpty);
    });

    test('reports its progress in bytes', () async {
      write('big.bin', 'x' * 5000);
      Directory(path('dst')).createSync();
      final reports = <FileProgress>[];

      await performFileOperation(
        FileTransferRequest(
          kind: FileTransferKind.copy,
          sources: [path('big.bin')],
          destination: path('dst'),
        ),
        environment: environment,
        onProgress: reports.add,
      );

      expect(reports.first.totalBytes, 5000);
      expect(reports.last.doneBytes, 5000);
      expect(reports.last.fraction, 1);
    });

    test('a cancelled copy leaves no half-copied entry', () async {
      write('tree/a.txt');
      write('tree/b.txt');
      Directory(path('dst')).createSync();
      var checks = 0;

      final result = await performFileOperation(
        FileTransferRequest(
          kind: FileTransferKind.copy,
          sources: [path('tree')],
          destination: path('dst'),
        ),
        environment: environment,
        // Cancelled once the copy is under way.
        isCancelled: () => ++checks > 3,
      );

      expect(result.cancelled, isTrue);
      expect(result.changes, isEmpty);
      expect(exists('dst/tree'), isFalse);
    });
  });

  group('conflicts', () {
    late FileTransferRequest request;

    setUp(() {
      write('src/a.txt', 'new');
      write('src/b.txt', 'new');
      write('dst/a.txt', 'old');
      request = FileTransferRequest(
        kind: FileTransferKind.copy,
        sources: [path('src/a.txt'), path('src/b.txt')],
        destination: path('dst'),
      );
    });

    test('are the sources the destination already names', () async {
      final conflicts = await findTransferConflicts(request);

      expect(conflicts.map((conflict) => conflict.source), [path('src/a.txt')]);
      expect(conflicts.single.existing, path('dst/a.txt'));
    });

    test('replace puts the existing entry in the trash', () async {
      await run(
        request.withResolutions({
          path('src/a.txt'): FileConflictResolution.replace,
        }),
      );

      expect(read('dst/a.txt'), 'new');
      expect(trashed(), ['a.txt']);
    });

    test('never replaces the folder holding the source', () async {
      write('d/photos/photos/a.jpg', 'picture');

      final result = await run(
        FileTransferRequest(
          kind: FileTransferKind.move,
          sources: [path('d/photos/photos')],
          destination: path('d'),
          resolutions: {
            path('d/photos/photos'): FileConflictResolution.replace,
          },
        ),
      );

      expect(result.error?.kind, FileErrorKind.alreadyExists);
      expect(read('d/photos/photos/a.jpg'), 'picture');
      expect(
        Directory(p.join(environment.homeTrash, 'files')).existsSync(),
        isFalse,
      );
    });

    test('keep both and skip', () async {
      await run(
        request.withResolutions({
          path('src/a.txt'): FileConflictResolution.keepBoth,
        }),
      );
      expect(read('dst/a.txt'), 'old');
      expect(read('dst/a (2).txt'), 'new');

      final skipped = await run(
        FileTransferRequest(
          kind: FileTransferKind.move,
          sources: [path('src/a.txt')],
          destination: path('dst'),
          resolutions: {path('src/a.txt'): FileConflictResolution.skip},
        ),
      );
      expect(skipped.changes, isEmpty);
      expect(read('src/a.txt'), 'new');
    });
  });

  group('move', () {
    test('renames into the destination', () async {
      write('src/tree/a.txt', 'alpha');
      Directory(path('dst')).createSync();

      final result = await run(
        FileTransferRequest(
          kind: FileTransferKind.move,
          sources: [path('src/tree')],
          destination: path('dst'),
        ),
      );

      expect(result.error, isNull);
      expect(read('dst/tree/a.txt'), 'alpha');
      expect(exists('src/tree'), isFalse);
    });

    test('a move where the entry already is does nothing', () async {
      write('a.txt');

      final result = await run(
        FileTransferRequest(
          kind: FileTransferKind.move,
          sources: [path('a.txt')],
          destination: home,
        ),
      );

      expect(result.changes, isEmpty);
      expect(exists('a.txt'), isTrue);
    });
  });

  group('create and rename', () {
    test('a new folder takes a free name', () async {
      Directory(path('New folder')).createSync();

      final result = await run(
        FileCreateFolderRequest(directory: home, name: 'New folder'),
      );

      expect(result.landedPaths, [path('New folder (2)')]);
      expect(Directory(path('New folder (2)')).existsSync(), isTrue);
    });

    test('a rename never replaces', () async {
      write('a.txt', 'alpha');
      write('b.txt', 'beta');

      final taken = await run(
        FileRenameRequest(path: path('a.txt'), name: 'b.txt'),
      );
      expect(taken.error?.kind, FileErrorKind.alreadyExists);
      expect(read('b.txt'), 'beta');

      final invalid = await run(
        FileRenameRequest(path: path('a.txt'), name: 'x/y'),
      );
      expect(invalid.error?.kind, FileErrorKind.invalidName);

      final renamed = await run(
        FileRenameRequest(path: path('a.txt'), name: 'c.txt'),
      );
      expect(renamed.landedPaths, [path('c.txt')]);
      expect(read('c.txt'), 'alpha');
    });
  });

  group('trash', () {
    test('follows the freedesktop layout', () async {
      write('my notes.txt', 'alpha');
      write('other/my notes.txt', 'beta');

      final result = await run(
        FileTrashRequest(
          paths: [path('my notes.txt'), path('other/my notes.txt')],
        ),
      );

      expect(result.error, isNull);
      expect(exists('my notes.txt'), isFalse);
      // The second takes a name of its own.
      expect(trashed(), ['my notes.txt', 'my notes.txt.2']);
      final info = File(
        p.join(environment.homeTrash, 'info', 'my notes.txt.trashinfo'),
      ).readAsStringSync();
      expect(info, startsWith('[Trash Info]\n'));
      expect(
        info,
        contains('Path=${path('my notes.txt').replaceAll(' ', '%20')}\n'),
      );
      expect(info, matches(RegExp(r'DeletionDate=\d{4}-\d\d-\d\dT\d\d:\d\d')));
    });

    test('a missing entry is reported', () async {
      final result = await run(FileTrashRequest(paths: [path('gone')]));

      expect(result.error?.kind, FileErrorKind.notFound);
    });

    test(
      'a top directory trash is the user one without a shared one',
      () async {
        final top = path('volume');
        Directory(top).createSync();

        expect(await topDirectoryTrash(top, 1000), p.join(top, '.Trash-1000'));

        // A shared `.Trash` that is not sticky is not trusted.
        Directory(p.join(top, '.Trash')).createSync();
        expect(await topDirectoryTrash(top, 1000), p.join(top, '.Trash-1000'));

        Process.runSync('chmod', ['1777', p.join(top, '.Trash')]);
        expect(
          await topDirectoryTrash(top, 1000),
          p.join(top, '.Trash', '1000'),
        );
      },
    );

    test('the mount point is the longest one holding the path', () {
      const mountInfo =
          '22 1 0:20 / / rw - ext4 /dev/root rw\n'
          '23 22 0:21 / /home rw - ext4 /dev/sda2 rw\n'
          r'24 22 0:22 / /media/my\040disk rw - vfat /dev/sdb1 rw'
          '\n';

      expect(mountPointOf('/home/me/a.txt', mountInfo), '/home');
      expect(mountPointOf('/homework/a.txt', mountInfo), '/');
      expect(mountPointOf('/media/my disk/a.txt', mountInfo), '/media/my disk');
    });
  });

  group('restore and delete forever', () {
    String trashed(String name) => p.join(environment.homeTrash, 'files', name);

    test('a trashed entry comes back where it was, undoably', () async {
      write('dir/my notes.txt', 'alpha');
      await run(FileTrashRequest(paths: [path('dir/my notes.txt')]));
      // Taken again meanwhile: it comes back beside.
      write('dir/my notes.txt', 'beta');

      final restore = await run(
        FileRestoreRequest(paths: [trashed('my notes.txt')]),
      );

      expect(restore.error, isNull);
      expect(restore.landedPaths, [path('dir/my notes (2).txt')]);
      expect(read('dir/my notes (2).txt'), 'alpha');
      expect(
        Directory(p.join(environment.homeTrash, 'info')).listSync(),
        isEmpty,
      );

      await run(FileUndoRequest(changes: restore.changes));
      expect(exists('dir/my notes (2).txt'), isFalse);
      expect(
        Directory(p.join(environment.homeTrash, 'files')).listSync(),
        hasLength(1),
      );
    });

    test('only what is in a trash is deleted for good', () async {
      write('a.txt');
      await run(FileTrashRequest(paths: [path('a.txt')]));

      final outside = await run(FileDeleteForeverRequest(paths: [path('dir')]));
      expect(outside.error?.kind, FileErrorKind.permissionDenied);

      final delete = await run(
        FileDeleteForeverRequest(paths: [trashed('a.txt')]),
      );
      expect(delete.error, isNull);
      expect(
        Directory(p.join(environment.homeTrash, 'files')).listSync(),
        isEmpty,
      );
      expect(
        Directory(p.join(environment.homeTrash, 'info')).listSync(),
        isEmpty,
      );
    });

    test('a trash info gives the original path', () {
      expect(
        trashInfoPathOf('/home/me/.local/share/Trash/files/a b'),
        '/home/me/.local/share/Trash/info/a b.trashinfo',
      );
      expect(
        trashInfoPathOf('/mnt/disk/.Trash-1000/files/x'),
        '/mnt/disk/.Trash-1000/info/x.trashinfo',
      );
      expect(trashInfoPathOf('/home/me/files/x'), isNull);

      expect(
        originalPathOfTrashInfo(
          '[Trash Info]\nPath=/home/me/a%20b\nDeletionDate=2026-01-01T00:00:00\n',
          trashRoot: '/home/me/.local/share/Trash',
        ),
        '/home/me/a b',
      );
      expect(
        originalPathOfTrashInfo(
          '[Trash Info]\nPath=photos/x.jpg\n',
          trashRoot: '/mnt/disk/.Trash-1000',
        ),
        '/mnt/disk/photos/x.jpg',
      );
      expect(
        originalPathOfTrashInfo(
          '[Trash Info]\nPath=x\n',
          trashRoot: '/mnt/disk/.Trash/1000',
        ),
        '/mnt/disk/x',
      );
    });
  });

  group('undo', () {
    test('restores what went to the trash', () async {
      write('dir/a.txt', 'alpha');

      final trash = await run(FileTrashRequest(paths: [path('dir')]));
      final undo = await run(FileUndoRequest(changes: trash.changes));

      expect(undo.error, isNull);
      expect(read('dir/a.txt'), 'alpha');
      expect(trashed(), isEmpty);
      expect(
        Directory(p.join(environment.homeTrash, 'info')).listSync(),
        isEmpty,
      );
    });

    test('moves back, and puts copies in the trash', () async {
      write('src/a.txt', 'alpha');
      write('src/b.txt', 'beta');
      Directory(path('dst')).createSync();

      final move = await run(
        FileTransferRequest(
          kind: FileTransferKind.move,
          sources: [path('src/a.txt')],
          destination: path('dst'),
        ),
      );
      final copy = await run(
        FileTransferRequest(
          kind: FileTransferKind.copy,
          sources: [path('src/b.txt')],
          destination: path('dst'),
        ),
      );
      await run(FileUndoRequest(changes: move.changes));
      await run(FileUndoRequest(changes: copy.changes));

      expect(read('src/a.txt'), 'alpha');
      expect(exists('dst/a.txt'), isFalse);
      expect(exists('dst/b.txt'), isFalse);
      expect(trashed(), ['b.txt']);
    });

    test('a replace undone brings the replaced entry back', () async {
      write('src/a.txt', 'new');
      write('dst/a.txt', 'old');

      final replace = await run(
        FileTransferRequest(
          kind: FileTransferKind.move,
          sources: [path('src/a.txt')],
          destination: path('dst'),
          resolutions: {path('src/a.txt'): FileConflictResolution.replace},
        ),
      );
      await run(FileUndoRequest(changes: replace.changes));

      expect(read('src/a.txt'), 'new');
      expect(read('dst/a.txt'), 'old');
    });

    test('a rename undone', () async {
      write('a.txt');

      final rename = await run(
        FileRenameRequest(path: path('a.txt'), name: 'b.txt'),
      );
      await run(FileUndoRequest(changes: rename.changes));

      expect(exists('a.txt'), isTrue);
      expect(exists('b.txt'), isFalse);
    });
  });

  test('an operation runs on an isolate of its own', () async {
    write('src/a.txt', 'alpha');
    Directory(path('dst')).createSync();

    final job = runFileOperationOnIsolate(
      FileTransferRequest(
        kind: FileTransferKind.copy,
        sources: [path('src/a.txt')],
        destination: path('dst'),
      ),
      environment: environment,
    );
    final result = await job.result;

    expect(result.error, isNull);
    expect(result.landedPaths, [path('dst/a.txt')]);
    expect(read('dst/a.txt'), 'alpha');
  });

  test('the home trash is under the data home', () {
    expect(
      homeTrashOf({'HOME': '/home/u', 'XDG_DATA_HOME': '/data'}),
      '/data/Trash',
    );
    expect(homeTrashOf({'HOME': '/home/u'}), '/home/u/.local/share/Trash');
    expect(
      homeTrashOf({'HOME': '/home/u', 'XDG_DATA_HOME': 'relative'}),
      '/home/u/.local/share/Trash',
    );
  });
}
