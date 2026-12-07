import 'package:flutter_test/flutter_test.dart';
import 'package:shell/files_app/model/files_places.dart';

void main() {
  test('the user folders come from user-dirs.dirs', () {
    const content = '''
# This file is written by xdg-user-dirs-update
XDG_DESKTOP_DIR="\$HOME/Bureau"
XDG_DOWNLOAD_DIR="\$HOME/Téléchargements"
XDG_TEMPLATES_DIR="\$HOME/"
XDG_DOCUMENTS_DIR="/data/docs"
XDG_UNKNOWN_DIR="\$HOME/x"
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
}
