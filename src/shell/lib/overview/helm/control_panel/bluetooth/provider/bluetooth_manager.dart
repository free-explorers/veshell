import 'package:async/async.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/model/bluetooth_manager_state.dart';
import 'package:shell/shared/bluez/provider/bluez_client.dart';

part 'bluetooth_manager.g.dart';

@riverpod
class BluetoothManager extends _$BluetoothManager {
  @override
  Future<BluetoothManagerState> build() async {
    final client = await ref.watch(bluezClientProvider.future);
    final subscription = StreamGroup.merge([
      client.adapterAdded,
      client.adapterRemoved,
      ...client.adapters.map((adapter) => adapter.propertiesChanged),
    ]).listen((_) => ref.invalidateSelf());
    ref.onDispose(subscription.cancel);
    return BluetoothManagerState(
      powered: client.adapters.any((adapter) => adapter.powered),
      discovering: client.adapters.any((adapter) => adapter.discovering),
      hasAdapter: client.adapters.isNotEmpty,
    );
  }

  /// Turns every adapter on or off. One that refuses (a hardware switch, an
  /// isolated instance) stays as it is, and so does the state showing it.
  Future<void> setPowered({required bool powered}) async {
    final client = await ref.read(bluezClientProvider.future);
    for (final adapter in client.adapters) {
      try {
        await adapter.setPowered(powered);
      } on Object catch (_) {}
    }
  }
}
