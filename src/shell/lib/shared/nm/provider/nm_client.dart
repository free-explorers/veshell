import 'package:nm/nm.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/shared/provider/dbus_client.dart';

part 'nm_client.g.dart';

const networkManagerBusName = 'org.freedesktop.NetworkManager';

/// The NetworkManager client every network control reads from.
///
/// It is rebuilt whenever NetworkManager takes its bus name again (a restart,
/// an upgrade): the old client's objects belong to the stopped daemon and
/// never change again. A NetworkManager that was not running yet when the
/// shell started is picked up the same way. The name's release is left
/// alone: connecting then would only fail, or activate again the daemon a
/// user just stopped.
@Riverpod(keepAlive: true)
Future<NetworkManagerClient> NmClient(Ref ref) async {
  final bus = ref.watch(dbusClientProvider);
  final client = NetworkManagerClient(bus: bus);
  ref.onDispose(client.close);

  // Subscribed before connecting: a daemon starting in between still
  // rebuilds the client.
  final ownerSubscription = bus.nameOwnerChanged
      .where(
        (event) =>
            event.name == networkManagerBusName && event.newOwner != null,
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(ownerSubscription.cancel);

  await client.connect();
  return client;
}
