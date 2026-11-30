import 'dart:async';

import 'package:bluez/bluez.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_manager.dart';
import 'package:shell/shared/bluez/provider/bluez_client.dart';

part 'bluetooth_discovery.g.dart';

/// Searches for devices as long as it is watched: the adapters scan from the
/// first listener, and stop with the last (scanning drains the battery, and
/// can break up audio). Turning Bluetooth on while watched starts the search.
///
/// Loading while the search starts.
@riverpod
Future<void> bluetoothDiscovery(Ref ref) async {
  final isPowered = ref.watch(
    bluetoothManagerProvider.select((state) => state.value?.powered ?? false),
  );
  if (!isPowered) return;
  // Watched: the client must outlive the search it stops.
  final client = await ref.watch(bluezClientProvider.future);
  if (!ref.mounted) return;
  final searching = <BlueZAdapter>[];
  ref.onDispose(() {
    for (final adapter in searching) {
      unawaited(adapter.stopDiscovery().catchError((_) {}));
    }
  });
  for (final adapter in client.adapters.where((adapter) => adapter.powered)) {
    if (!ref.mounted) return;
    try {
      // Added first: disposed while it starts, the search must stop too.
      searching.add(adapter);
      await adapter.startDiscovery();
    } on Object catch (_) {
      // Refused: the state says the adapter is not discovering.
    }
  }
}
