import 'package:path/path.dart' as p;
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';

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
/// breadcrumb, a sibling) agrees. Two siblings, [roots] included (the home
/// and the trash), are at the same depth whatever their paths.
FilesNavigationDirection filesNavigationDirection(
  String from,
  String to, {
  Set<String> roots = const {},
}) {
  // The Places level is above every root, `/` included.
  if (to == filesPlacesPath && from != filesPlacesPath) {
    return FilesNavigationDirection.backward;
  }
  if (from == filesPlacesPath && to != filesPlacesPath) {
    return FilesNavigationDirection.forward;
  }
  if (filesParentOf(from, roots: roots) == filesParentOf(to, roots: roots)) {
    return FilesNavigationDirection.none;
  }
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

/// The parent of [path]: the Places level for `/` and the other [roots]
/// (the home, the trash...), so going up from the home lists the places
/// rather than `/home`; `null` on the Places level itself.
String? filesParentOf(String path, {Set<String> roots = const {}}) {
  if (isFilesPseudoPath(path)) {
    return path == filesPlacesPath ? null : filesPlacesPath;
  }
  final normalized = p.normalize(path);
  if (normalized == '/' || roots.contains(normalized)) {
    return filesPlacesPath;
  }
  return p.dirname(normalized);
}

/// Navigation of a Files tile, as pure transitions of its [FilesNativeState].
///
/// Every move to another folder goes through [goTo], so the selection and the
/// scroll position follow the same rules whatever started it.
extension FilesNavigation on FilesNativeState {
  /// Shows [target], with [select] selected, or nothing: a folder arrived
  /// in, going down or up, shows its own preview until an entry is picked.
  FilesNativeState goTo(String target, {String? select}) {
    final normalized = isFilesPseudoPath(target) ? target : p.normalize(target);
    if (normalized == path) {
      return select == null ? this : copyWith(selectedPath: select);
    }
    return copyWith(path: normalized, selectedPath: select, scrollOffset: 0);
  }

  /// Goes up to the parent folder; from a root of [roots], to the Places
  /// level. Nothing is selected there (the folder clicked is the target),
  /// unless [selectLeft]: the keyboard keeps its place on the folder left.
  FilesNativeState up({Set<String> roots = const {}, bool selectLeft = false}) {
    final parent = filesParentOf(path, roots: roots);
    if (parent == null) {
      return this;
    }
    return goTo(parent, select: selectLeft ? path : null);
  }

  /// Selects [entryPath] in the current folder (or nothing).
  FilesNativeState select(String? entryPath) =>
      entryPath == selectedPath ? this : copyWith(selectedPath: entryPath);

  /// Records where the current folder's list is scrolled to.
  FilesNativeState scrolledTo(double offset) =>
      offset == scrollOffset ? this : copyWith(scrollOffset: offset);
}
