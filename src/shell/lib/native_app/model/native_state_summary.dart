import 'package:shell/files_app/model/files_places.dart';
import 'package:shell/native_app/model/native_state.serializable.dart';

/// What a closed native tile reopens on, in a few words: the object of its
/// placeholder's Resume action and the title of its tab.
///
/// A Files window is summed up by its folder, with the home directory spelled
/// `~` ([homeDirectory]), so `~/Documents` rather than `/home/user/Documents`,
/// the trash's files ([trash]) by its name, and the Places level by
/// [placesLabel].
String nativeStateSummary(
  NativeState state, {
  String? homeDirectory,
  ({String path, String label})? trash,
  String? placesLabel,
}) => switch (state) {
  FilesNativeState(:final path)
      when placesLabel != null && isFilesPseudoPath(path) =>
    placesLabel,
  FilesNativeState(:final path) => _displayPath(path, homeDirectory, trash),
};

String _displayPath(
  String path,
  String? home,
  ({String path, String label})? trash,
) {
  if (trash != null) {
    if (path == trash.path) {
      return trash.label;
    }
    if (path.startsWith('${trash.path}/')) {
      return '${trash.label}${path.substring(trash.path.length)}';
    }
  }
  if (home == null || home.isEmpty || home == '/') {
    return path;
  }
  if (path == home) {
    return '~';
  }
  if (path.startsWith('$home/')) {
    return '~${path.substring(home.length)}';
  }
  return path;
}
