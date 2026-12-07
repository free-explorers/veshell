import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/files_app/model/file_operations.dart';
import 'package:shell/files_app/model/files_places.dart';

part 'files_places.g.dart';

/// The places of the Files menu: the home, the user's folders that exist, the
/// GTK bookmarks, and the trash. Read when the menu opens.
@riverpod
Future<List<FilesPlace>> filesPlaces(Ref ref) async {
  final environment = Platform.environment;
  final home = environment['HOME'] ?? '/';
  final configHome = switch (environment['XDG_CONFIG_HOME']) {
    final String path when path.isNotEmpty && p.isAbsolute(path) => path,
    _ => p.join(home, '.config'),
  };

  Future<String> read(String path) async {
    try {
      return await File(path).readAsString();
    } on FileSystemException {
      return '';
    }
  }

  Future<bool> isFolder(String path) async =>
      await FileSystemEntity.type(path) == FileSystemEntityType.directory;

  final userDirectories = parseUserDirectories(
    await read(p.join(configHome, 'user-dirs.dirs')),
    home: home,
  );
  final bookmarks = parseGtkBookmarks(
    await read(p.join(configHome, 'gtk-3.0', 'bookmarks')),
  );
  return [
    FilesPlace(path: home, name: p.basename(home), kind: FilesPlaceKind.home),
    for (final place in userDirectories)
      if (await isFolder(place.path)) place,
    for (final place in bookmarks)
      if (await isFolder(place.path)) place,
    FilesPlace(
      path: p.join(FileOperationEnvironment.current().homeTrash, 'files'),
      name: '',
      kind: FilesPlaceKind.trash,
    ),
  ];
}
