import 'package:flutter/foundation.dart' show immutable;
import 'package:path/path.dart' as p;

/// What kind of place a [FilesPlace] is, for its icon.
enum FilesPlaceKind {
  /// The filesystem's root, `/`.
  root,
  home,
  desktop,
  documents,
  download,
  music,
  pictures,
  videos,
  templates,
  publicShare,
  bookmark,
  trash,

  /// A volume mounted for the user (`/run/media`, `/media`), or one UDisks
  /// can mount.
  volume,

  /// A removable volume.
  removable,
}

/// The Places level, above the roots: `/`, the home, the trash, and the
/// places outside the home. Going up from one of them leads there.
const filesPlacesPath = 'places:';

/// The prefix of an unmounted volume's place: its device follows. Entering it
/// mounts the volume, then shows its mount point.
const filesVolumePrefix = 'volume:';

/// Whether [path] is one of the Places level's pseudo paths, not a folder.
bool isFilesPseudoPath(String path) =>
    path == filesPlacesPath || path.startsWith(filesVolumePrefix);

/// A folder the places menu goes to.
@immutable
class FilesPlace {
  const FilesPlace({
    required this.path,
    required this.name,
    required this.kind,
  });

  final String path;
  final String name;
  final FilesPlaceKind kind;

  @override
  bool operator ==(Object other) =>
      other is FilesPlace &&
      other.path == path &&
      other.name == name &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(path, name, kind);
}

const Map<String, FilesPlaceKind> _userDirectoryKinds = {
  'XDG_DESKTOP_DIR': FilesPlaceKind.desktop,
  'XDG_DOCUMENTS_DIR': FilesPlaceKind.documents,
  'XDG_DOWNLOAD_DIR': FilesPlaceKind.download,
  'XDG_MUSIC_DIR': FilesPlaceKind.music,
  'XDG_PICTURES_DIR': FilesPlaceKind.pictures,
  'XDG_VIDEOS_DIR': FilesPlaceKind.videos,
  'XDG_TEMPLATES_DIR': FilesPlaceKind.templates,
  'XDG_PUBLICSHARE_DIR': FilesPlaceKind.publicShare,
};

/// The user's folders from `user-dirs.dirs` ([content]), in the menu's order:
/// `XDG_DOCUMENTS_DIR="$HOME/Documents"` lines, `$HOME` expanded to [home].
/// A folder set to the home itself means "none" and is left out.
List<FilesPlace> parseUserDirectories(String content, {required String home}) {
  final byKind = <FilesPlaceKind, String>{};
  for (final line in content.split('\n')) {
    final match = RegExp(
      r'^\s*(XDG_\w+_DIR)\s*=\s*"(.*)"\s*$',
    ).firstMatch(line);
    final kind = match == null ? null : _userDirectoryKinds[match.group(1)];
    if (kind == null) {
      continue;
    }
    var value = match!.group(2)!;
    if (value.startsWith(r'$HOME')) {
      value = home + value.substring(5);
    }
    if (!p.isAbsolute(value) || p.equals(value, home)) {
      continue;
    }
    byKind[kind] = p.normalize(value);
  }
  return [
    for (final kind in FilesPlaceKind.values)
      if (byKind[kind] case final path?)
        FilesPlace(path: path, name: p.basename(path), kind: kind),
  ];
}

/// The GTK bookmarks ([content], `~/.config/gtk-3.0/bookmarks`): a `file://`
/// URI, then an optional label, per line. Remote ones are left out.
List<FilesPlace> parseGtkBookmarks(String content) => [
  for (final line in content.split('\n'))
    if (line.trim().isNotEmpty) ?_bookmark(line.trim()),
];

FilesPlace? _bookmark(String line) {
  final space = line.indexOf(' ');
  final uri = Uri.tryParse(space < 0 ? line : line.substring(0, space));
  if (uri == null || uri.scheme != 'file') {
    return null;
  }
  final String path;
  try {
    path = Uri.decodeComponent(uri.path);
    // A malformed percent escape is an ArgumentError.
    // ignore: avoid_catching_errors
  } on ArgumentError {
    return null;
  }
  final label = space < 0 ? '' : line.substring(space + 1).trim();
  return FilesPlace(
    path: path,
    name: label.isNotEmpty ? label : p.basename(path),
    kind: FilesPlaceKind.bookmark,
  );
}

/// [content] with a bookmark of the folder [path], named [label] (by the
/// folder when empty): the one there is renamed in place, a new one goes to
/// the end. The other lines stay as they are.
String withGtkBookmark(String content, String path, {String label = ''}) {
  final trimmed = label.trim();
  final line = [
    Uri.file(path).toString(),
    if (trimmed.isNotEmpty && trimmed != p.basename(path)) trimmed,
  ].join(' ');
  final lines = _gtkBookmarkLines(content);
  final index = lines.indexWhere((line) => _bookmark(line)?.path == path);
  if (index < 0) {
    lines.add(line);
  } else {
    lines[index] = line;
  }
  return _joinLines(lines);
}

/// [content] without the bookmark of the folder [path].
String withoutGtkBookmark(String content, String path) => _joinLines(
  _gtkBookmarkLines(
    content,
  ).where((line) => _bookmark(line)?.path != path).toList(),
);

List<String> _gtkBookmarkLines(String content) => [
  for (final line in content.split('\n'))
    if (line.trim().isNotEmpty) line.trim(),
];

String _joinLines(List<String> lines) =>
    lines.isEmpty ? '' : '${lines.join('\n')}\n';

/// Whether [folder] is a trash's `files/` directory, whose entries restore
/// and delete for good rather than go to the trash.
bool isTrashFilesFolder(String folder) {
  if (p.basename(folder) != 'files') {
    return false;
  }
  final root = p.dirname(folder);
  return p.basename(root) == 'Trash' ||
      p.basename(root).startsWith('.Trash-') ||
      p.basename(p.dirname(root)) == '.Trash';
}

/// Whether [path] is a trash's `files/` directory or inside one: the trash's
/// contents, which are copied out, restored or deleted for good, never
/// changed in place (a `.trashinfo` describes each of its entries).
bool isInTrashFiles(String path) {
  var folder = p.normalize(path);
  while (true) {
    if (isTrashFilesFolder(folder)) {
      return true;
    }
    final parent = p.dirname(folder);
    if (parent == folder) {
      return false;
    }
    folder = parent;
  }
}
