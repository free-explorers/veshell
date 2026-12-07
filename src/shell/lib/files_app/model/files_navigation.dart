import 'package:path/path.dart' as p;
import 'package:shell/native_app/model/native_state.serializable.dart';

/// Which way the panes slide for a navigation.
enum FilesNavigationDirection {
  /// Deeper: the panes slide out to the left, the entered folder comes in
  /// from the right.
  forward,

  /// Shallower: the reverse movement.
  backward,

  /// Same depth (a sibling shown from the parent column): nothing slides
  /// sideways, only the contents change.
  none,
}

/// The direction the panes slide in to go from [from] to [to], from the
/// folders' depth only, so every navigation (entering, going up, a
/// breadcrumb, a sibling) agrees.
FilesNavigationDirection filesNavigationDirection(String from, String to) {
  final fromDepth = _depth(from);
  final toDepth = _depth(to);
  if (toDepth > fromDepth) {
    return FilesNavigationDirection.forward;
  }
  if (toDepth < fromDepth) {
    return FilesNavigationDirection.backward;
  }
  return FilesNavigationDirection.none;
}

int _depth(String path) =>
    path.split('/').where((segment) => segment.isNotEmpty).length;

/// The parent of [path], or `null` at the filesystem root.
String? filesParentOf(String path) {
  final normalized = p.normalize(path);
  if (normalized == '/') {
    return null;
  }
  return p.dirname(normalized);
}

/// The entry directly under [ancestor] on the way down to [path], or `null`
/// when [path] is not below [ancestor].
String? filesChildOnPath({required String ancestor, required String path}) {
  final prefix = ancestor == '/' ? '/' : '$ancestor/';
  if (!path.startsWith(prefix)) {
    return null;
  }
  final first = path.substring(prefix.length).split('/').first;
  return first.isEmpty ? null : '$prefix$first';
}

/// Navigation of a Files tile, as pure transitions of its [FilesNativeState].
///
/// Every move to another folder goes through [goTo], so the selection and the
/// scroll position follow the same rules whatever started it.
extension FilesNavigation on FilesNativeState {
  /// Shows [target].
  ///
  /// The selection is the entry leading back to where we came from when
  /// [target] is one of its ancestors (going up pre-selects the folder we
  /// left), else [select], else nothing (the view selects the first entry
  /// once the listing loads).
  FilesNativeState goTo(String target, {String? select}) {
    final normalized = p.normalize(target);
    if (normalized == path) {
      return select == null ? this : copyWith(selectedPath: select);
    }
    return copyWith(
      path: normalized,
      selectedPath:
          select ?? filesChildOnPath(ancestor: normalized, path: path),
      scrollOffset: 0,
    );
  }

  /// Goes up to the parent folder, selecting the folder we left.
  FilesNativeState up() {
    final parent = filesParentOf(path);
    return parent == null ? this : goTo(parent);
  }

  /// Selects [entryPath] in the current folder (or nothing).
  FilesNativeState select(String? entryPath) =>
      entryPath == selectedPath ? this : copyWith(selectedPath: entryPath);

  /// Records where the current folder's list is scrolled to.
  FilesNativeState scrolledTo(double offset) =>
      offset == scrollOffset ? this : copyWith(scrollOffset: offset);
}
