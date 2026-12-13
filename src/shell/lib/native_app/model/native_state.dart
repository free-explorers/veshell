/// The exact state of a native tile: kept in the tile while it is closed, and
/// what it reopens on.
///
/// Each native application defines its own (see `NativeApplication`), a
/// value class that encodes to JSON. The tile stores it with its
/// application's `NativeApplication.stateKey`, which finds the application
/// that decodes it again (`NativeStateConverter`).
abstract interface class NativeState {
  Map<String, dynamic> toJson();
}
