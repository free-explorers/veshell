import 'package:freezed_annotation/freezed_annotation.dart';

part 'bluetooth_manager_state.freezed.dart';

@freezed
abstract class BluetoothManagerState with _$BluetoothManagerState {
  factory BluetoothManagerState({
    required bool powered,
    required bool discovering,

    /// Whether BlueZ has any adapter: the Helm hides Bluetooth without one.
    @Default(true) bool hasAdapter,
  }) = _BluetoothManagerState;
}
