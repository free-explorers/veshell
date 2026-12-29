import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/shared/util/logger.dart';

part 'gtk_bookmarks.g.dart';

/// Where the user's applications keep their settings (`$XDG_CONFIG_HOME`,
/// `~/.config` by default).
String userConfigDirectory(Map<String, String> environment) =>
    switch (environment['XDG_CONFIG_HOME']) {
      final String path when path.isNotEmpty && p.isAbsolute(path) => path,
      _ => p.join(environment['HOME'] ?? '/', '.config'),
    };

/// The file of the folders bookmarked, shared by the GTK applications and
/// their file choosers.
@Riverpod(keepAlive: true)
File gtkBookmarksFile(Ref ref) => File(
  p.join(userConfigDirectory(Platform.environment), 'gtk-3.0', 'bookmarks'),
);

/// The folders bookmarked (`gtk-3.0/bookmarks`) that exist, in their order;
/// read again when the file changes, whoever changes it.
@Riverpod(keepAlive: true)
class GtkBookmarks extends _$GtkBookmarks {
  @override
  Future<List<FilesPlace>> build() async {
    final file = ref.watch(gtkBookmarksFileProvider);
    _watch(file);
    return [
      for (final place in parseGtkBookmarks(await _read(file)))
        if (await FileSystemEntity.isDirectory(place.path)) place,
    ];
  }

  /// Bookmarks the folder [path], named [label] (by the folder when empty);
  /// renames the bookmark there is.
  Future<void> set(String path, {String label = ''}) =>
      _edit((content) => withGtkBookmark(content, path, label: label));

  /// Removes the bookmark of the folder [path].
  Future<void> remove(String path) =>
      _edit((content) => withoutGtkBookmark(content, path));

  /// The edits asked, one after the other: each reads what the last wrote.
  Future<void> _edits = Future.value();

  Future<void> _edit(String Function(String content) edit) {
    final file = ref.read(gtkBookmarksFileProvider);
    return _edits = _edits.then((_) async {
      try {
        // Through a link to it (a file kept with the user's dotfiles).
        final target = file.existsSync()
            ? File(await file.resolveSymbolicLinks())
            : await file.create(recursive: true);
        await target.writeAsString(edit(await _read(target)), flush: true);
      } on FileSystemException catch (error) {
        platformLog.warning('Could not write the bookmarks: $error');
      }
      if (ref.mounted) {
        ref.invalidateSelf();
      }
    });
  }

  static Future<String> _read(File file) async {
    try {
      return await file.readAsString();
    } on FileSystemException {
      return '';
    }
  }

  /// Reads the file again as it changes, or as its directory comes.
  void _watch(File file) {
    final directory = file.parent;
    final watched = directory.existsSync() ? directory : directory.parent;
    if (!watched.existsSync()) {
      return;
    }
    final paths = {p.normalize(file.path), p.normalize(directory.path)};
    final subscription = watched.watch().listen((event) {
      final changed = [
        event.path,
        if (event is FileSystemMoveEvent) ?event.destination,
      ];
      if (changed.map(p.normalize).any(paths.contains)) {
        ref.invalidateSelf();
      }
      // Not watchable: read again once written from here.
    }, onError: (Object _) {});
    ref.onDispose(subscription.cancel);
  }
}
