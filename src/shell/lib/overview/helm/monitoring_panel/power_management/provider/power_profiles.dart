import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/model/power_profiles_state.dart';
import 'package:shell/shared/provider/dbus_client.dart';

part 'power_profiles.g.dart';

/// Injectable boundary: tests never change the machine's profile.
abstract class PowerProfilesService {
  Stream<void> get changes;

  /// `null` without a daemon.
  Future<PowerProfilesState?> read();
  Future<void> activate(String profile);
}

/// The power profiles daemon (power-profiles-daemon, tuned-ppd), under its
/// name since version 0.20, or else its former one.
class PowerProfilesDaemon implements PowerProfilesService {
  PowerProfilesDaemon(DBusClient client)
    : _candidates = [
        for (final (name, path) in const [
          (
            'org.freedesktop.UPower.PowerProfiles',
            '/org/freedesktop/UPower/PowerProfiles',
          ),
          ('net.hadess.PowerProfiles', '/net/hadess/PowerProfiles'),
        ])
          DBusRemoteObject(client, name: name, path: DBusObjectPath(path)),
      ];

  final List<DBusRemoteObject> _candidates;

  /// The candidate that last answered.
  DBusRemoteObject? _object;

  @override
  Stream<void> get changes =>
      (_object ?? _candidates.first).propertiesChanged.map((_) {});

  @override
  Future<PowerProfilesState?> read() async {
    for (final object in _candidates) {
      try {
        // Each names its interface as its service.
        final properties = await object.getAllProperties(object.name);
        _object = object;
        return PowerProfilesState.fromProperties(properties);
      } on Object catch (_) {
        // Not this name, or no daemon at all.
      }
    }
    return null;
  }

  @override
  Future<void> activate(String profile) async {
    final object = _object ?? _candidates.first;
    await object.callMethod(
      'org.freedesktop.DBus.Properties',
      'Set',
      [
        DBusString(object.name),
        const DBusString('ActiveProfile'),
        DBusVariant(DBusString(profile)),
      ],
      replySignature: DBusSignature(''),
      allowInteractiveAuthorization: true,
    );
  }
}

@riverpod
PowerProfilesService powerProfilesService(Ref ref) =>
    PowerProfilesDaemon(ref.watch(dbusClientProvider));

/// The machine's power profiles, followed as they change (from here, another
/// tool, or a key); `null` without a daemon. The daemon owns the choice: it is
/// not one of Veshell's settings.
@riverpod
class PowerProfiles extends _$PowerProfiles {
  @override
  Future<PowerProfilesState?> build() async {
    final service = ref.watch(powerProfilesServiceProvider);
    final state = await service.read();
    if (state == null || !ref.mounted) return state;
    final subscription = service.changes.listen(
      (_) => ref.invalidateSelf(),
      onError: (Object _) {},
    );
    ref.onDispose(subscription.cancel);
    // What changed before the subscription.
    return await service.read() ?? state;
  }

  /// Activates [profile], releasing what applications asked for. Whether the
  /// daemon accepted.
  Future<bool> activate(String profile) async {
    try {
      await ref.read(powerProfilesServiceProvider).activate(profile);
    } on Object catch (_) {
      return false;
    }
    if (ref.mounted) ref.invalidateSelf();
    return true;
  }
}
