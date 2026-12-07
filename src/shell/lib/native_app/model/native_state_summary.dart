import 'package:shell/native_app/model/native_state.serializable.dart';

/// What a closed native tile reopens on, in a few words: the object of its
/// placeholder's Resume action and the title of its tab.
///
/// A Files window is summed up by its folder, with the home directory spelled
/// `~` ([homeDirectory]), so `~/Documents` rather than `/home/user/Documents`.
String nativeStateSummary(NativeState state, {String? homeDirectory}) =>
    switch (state) {
      FilesNativeState(:final path) => _displayPath(path, homeDirectory),
    };

String _displayPath(String path, String? home) {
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
