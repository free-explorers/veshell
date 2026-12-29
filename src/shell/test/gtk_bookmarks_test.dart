import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/gtk_bookmarks.dart';

void main() {
  group('the file', () {
    const content = 'sftp://host/remote Remote\nfile:///srv/a%20b Old\n';

    test('renames in place and keeps the other lines', () {
      expect(
        withGtkBookmark(content, '/srv/a b', label: 'New name'),
        'sftp://host/remote Remote\nfile:///srv/a%20b New name\n',
      );
      // Named by the folder: nothing to say.
      expect(
        withGtkBookmark(content, '/srv/a b'),
        'sftp://host/remote Remote\nfile:///srv/a%20b\n',
      );
    });

    test('adds to the end and removes', () {
      final added = withGtkBookmark(content, '/srv/été');
      expect(added, startsWith(content));
      expect(parseGtkBookmarks(added).last.path, '/srv/été');
      expect(withoutGtkBookmark(added, '/srv/été'), content);
      expect(withoutGtkBookmark('file:///srv\n', '/srv'), '');
    });
  });

  group('the provider', () {
    late Directory directory;
    late File file;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('gtk_bookmarks');
      addTearDown(() => directory.deleteSync(recursive: true));
      file = File('${directory.path}/config/gtk-3.0/bookmarks');
    });

    ProviderContainer start() {
      final container = ProviderContainer(
        overrides: [gtkBookmarksFileProvider.overrideWithValue(file)],
      );
      addTearDown(container.dispose);
      container.listen(gtkBookmarksProvider, (_, _) {});
      return container;
    }

    Future<List<String>> names(ProviderContainer container) async => [
      for (final place in await container.read(gtkBookmarksProvider.future))
        place.name,
    ];

    test('lists the folders there are, and edits them', () async {
      final container = start();
      expect(await names(container), isEmpty);

      final bookmarks = container.read(gtkBookmarksProvider.notifier);
      final folder = Directory('${directory.path}/Music')..createSync();
      await bookmarks.set(folder.path);
      await bookmarks.set('${directory.path}/gone');
      expect(await names(container), ['Music']);

      await bookmarks.set(folder.path, label: 'Songs');
      expect(await names(container), ['Songs']);
      await bookmarks.remove(folder.path);
      expect(await names(container), isEmpty);
    });

    test('follows a link to the file', () async {
      file.parent.createSync(recursive: true);
      final target = File('${directory.path}/dotfiles')..createSync();
      Link(file.path).createSync(target.path);

      await start()
          .read(gtkBookmarksProvider.notifier)
          .set(directory.path, label: 'Here');
      expect(FileSystemEntity.isLinkSync(file.path), isTrue);
      expect(target.readAsStringSync(), endsWith(' Here\n'));
    });

    test('is read again when another application changes it', () async {
      file.parent.createSync(recursive: true);
      final container = start();
      expect(await names(container), isEmpty);
      file.writeAsStringSync('${Uri.file(directory.path)} Shared\n');
      for (var i = 0; i < 50 && (await names(container)).isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(await names(container), ['Shared']);
    });
  });
}
