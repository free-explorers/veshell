import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shell/shared/util/file.dart';

void main() {
  late Directory directory;
  late String path;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('veshell_write_file_');
    path = '${directory.path}/state.json';
  });

  tearDown(() {
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });

  /// Waits for the debounced writes to end with [content] in place.
  Future<void> written(String content) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    final file = File(path);
    while (!file.existsSync() || file.readAsStringSync() != content) {
      if (DateTime.now().isAfter(deadline)) fail('$content never written');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('coalesces rapid writes and keeps the last content', () async {
    for (var i = 0; i < 25; i++) {
      await writeFileAtomically(path, 'value-$i');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await written('value-24');

    expect(File(path).readAsStringSync(), 'value-24');
    // The temp file is renamed away, never left next to the real one.
    expect(File('$path.tmp').existsSync(), isFalse);
  });

  test('serializes overlapping flushes without unhandled errors', () async {
    final errors = <Object>[];
    await runZonedGuarded(() async {
      // Fire writes across several debounce windows so the per-path chain has
      // to queue them, and never await: a shared temp file would race here.
      for (var i = 0; i < 40; i++) {
        unawaited(writeFileAtomically(path, 'burst-$i'));
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      await written('burst-39');
    }, (error, stackTrace) => errors.add(error));

    expect(errors, isEmpty);
    expect(File(path).readAsStringSync(), 'burst-39');
    expect(File('$path.tmp').existsSync(), isFalse);
  });

  test('flush writes a pending debounced value without waiting', () async {
    unawaited(writeFileAtomically(path, 'flushed'));
    await flushPendingWrites();

    expect(File(path).readAsStringSync(), 'flushed');
    expect(File('$path.tmp').existsSync(), isFalse);
  });

  test('a discarded pending write is never flushed', () async {
    unawaited(writeFileAtomically(path, 'discarded'));
    discardPendingWrite(path);
    await flushPendingWrites();

    expect(File(path).existsSync(), isFalse);
  });

  test('a queued delete wins over a pending write', () async {
    await writeFileAtomicallyNow(path, 'existing');
    unawaited(writeFileAtomically(path, 'pending'));

    await deleteFileQueued(path);
    await flushPendingWrites();

    expect(File(path).existsSync(), isFalse);
  });

  test('flushed files are owner-readable only', () async {
    await writeFileAtomically(path, 'private');
    await flushPendingWrites();

    // chmod(1) permission bits for 0600.
    expect(FileStat.statSync(path).mode & 0x1FF, 0x180);
  });
}
