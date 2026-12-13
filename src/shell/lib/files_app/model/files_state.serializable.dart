import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/native_app/model/native_state.dart';

part 'files_state.serializable.freezed.dart';
part 'files_state.serializable.g.dart';

/// A Files window: the folder it shows (absolute path), the entry selected
/// in it, where its list was scrolled to, and the share of its width its
/// preview takes when dragged (none: the default share).
@freezed
abstract class FilesNativeState with _$FilesNativeState implements NativeState {
  const factory FilesNativeState({
    required String path,
    String? selectedPath,
    @Default(0) double scrollOffset,
    double? previewFraction,
  }) = _FilesNativeState;

  factory FilesNativeState.fromJson(Map<String, dynamic> json) =>
      _$FilesNativeStateFromJson(json);
}
