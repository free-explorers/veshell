import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/native_app/model/native_state.dart';

part 'terminal_state.serializable.freezed.dart';
part 'terminal_state.serializable.g.dart';

/// A Terminal: the directory its shell was last in, which the next shell
/// starts in. Its content and command history are kept by the compositor,
/// under the tile's uuid.
@freezed
abstract class TerminalNativeState
    with _$TerminalNativeState
    implements NativeState {
  const factory TerminalNativeState({required String cwd}) =
      _TerminalNativeState;

  factory TerminalNativeState.fromJson(Map<String, dynamic> json) =>
      _$TerminalNativeStateFromJson(json);
}
