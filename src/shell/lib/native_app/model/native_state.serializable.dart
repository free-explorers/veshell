import 'package:freezed_annotation/freezed_annotation.dart';

part 'native_state.serializable.freezed.dart';
part 'native_state.serializable.g.dart';

/// An application the shell draws itself, whose windows are tiles.
///
/// Its app id is stable and never comes from a Wayland client: a native tile
/// skips the matching algorithm entirely.
enum NativeApp {
  files('veshell.files');

  const NativeApp(this.appId);

  /// The desktop-file id the shell lists the application under.
  final String appId;

  /// The native application with [appId], or `null` for any other id.
  static NativeApp? forAppId(String appId) {
    for (final app in values) {
      if (app.appId == appId) {
        return app;
      }
    }
    return null;
  }
}

/// The exact state of a native tile: kept in the tile while it is closed, and
/// what it reopens on.
@freezed
sealed class NativeState with _$NativeState {
  /// A Files window: the folder it shows (absolute path), the entry selected
  /// in it, where its list was scrolled to, and the share of its width its
  /// preview takes when dragged (none: the default share).
  const factory NativeState.files({
    required String path,
    String? selectedPath,
    @Default(0) double scrollOffset,
    double? previewFraction,
  }) = FilesNativeState;

  factory NativeState.fromJson(Map<String, dynamic> json) =>
      _$NativeStateFromJson(json);
}

/// The application a [NativeState] belongs to.
extension NativeStateApp on NativeState {
  NativeApp get app => switch (this) {
    FilesNativeState() => NativeApp.files,
  };
}

/// The state a new window of [app] opens on, given the user's
/// [homeDirectory].
NativeState initialNativeState(NativeApp app, {String? homeDirectory}) =>
    switch (app) {
      NativeApp.files => NativeState.files(
        path: homeDirectory == null || homeDirectory.isEmpty
            ? '/'
            : homeDirectory,
      ),
    };
