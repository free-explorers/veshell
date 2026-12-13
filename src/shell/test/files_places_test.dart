import 'package:flutter_test/flutter_test.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/files_places.dart';

void main() {
  test('the user folders come from user-dirs.dirs', () {
    const content = r'''
# This file is written by xdg-user-dirs-update
XDG_DESKTOP_DIR="$HOME/Bureau"
XDG_DOWNLOAD_DIR="$HOME/Téléchargements"
XDG_TEMPLATES_DIR="$HOME/"
XDG_DOCUMENTS_DIR="/data/docs"
XDG_UNKNOWN_DIR="$HOME/x"
''';

    final places = parseUserDirectories(content, home: '/home/me');

    expect(places.map((place) => (place.kind, place.path, place.name)), [
      (FilesPlaceKind.desktop, '/home/me/Bureau', 'Bureau'),
      (FilesPlaceKind.documents, '/data/docs', 'docs'),
      (FilesPlaceKind.download, '/home/me/Téléchargements', 'Téléchargements'),
    ]);
  });

  test('the bookmarks are the local GTK ones, with their labels', () {
    const content = '''
file:///home/me/Projects
file:///home/me/My%20Music Tunes
sftp://server/home
''';

    expect(
      parseGtkBookmarks(content).map((place) => (place.path, place.name)),
      [('/home/me/Projects', 'Projects'), ('/home/me/My Music', 'Tunes')],
    );
  });

  test('a trash files folder is recognized', () {
    expect(isTrashFilesFolder('/home/me/.local/share/Trash/files'), isTrue);
    expect(isTrashFilesFolder('/mnt/disk/.Trash-1000/files'), isTrue);
    expect(isTrashFilesFolder('/mnt/disk/.Trash/1000/files'), isTrue);
    expect(isTrashFilesFolder('/home/me/files'), isFalse);
  });

  test('the roots: /, the home, the trash, then places outside the home', () {
    const home = '/home/u';
    final roots = filesRootsOf(
      const [
        FilesPlace(path: '/', name: '/', kind: FilesPlaceKind.root),
        FilesPlace(path: home, name: 'u', kind: FilesPlaceKind.home),
        FilesPlace(
          path: '/home/u/Music',
          name: 'Music',
          kind: FilesPlaceKind.music,
        ),
        FilesPlace(
          path: '/home/u/Projects',
          name: 'Projects',
          kind: FilesPlaceKind.bookmark,
        ),
        FilesPlace(
          path: '/srv/data',
          name: 'data',
          kind: FilesPlaceKind.bookmark,
        ),
        FilesPlace(
          path: '/run/media/u/USB',
          name: 'USB',
          kind: FilesPlaceKind.volume,
        ),
        FilesPlace(
          path: '/home/u/.local/share/Trash/files',
          name: '',
          kind: FilesPlaceKind.trash,
        ),
      ],
      home: home,
      homeLabel: 'Home',
      trashLabel: 'Trash',
    );
    expect(
      [for (final root in roots) root.name],
      ['/', 'Home', 'Trash', 'data', 'USB'],
    );
  });
}
