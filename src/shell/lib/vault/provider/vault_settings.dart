import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/settings/provider/settings_properties.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:uuid/uuid.dart';

part 'vault_settings.g.dart';

const vaultProfilesPath = 'passwordManagers.profiles';
const vaultLockWithSessionPath = 'passwordManagers.lockWithSession';

/// The vaults the user added, in their order.
@riverpod
class VaultProfiles extends _$VaultProfiles {
  @override
  List<VaultProfile> build() => [
    if (ref.watch(jsonValueByPathProvider(vaultProfilesPath))
        case final List<dynamic> list)
      for (final item in list)
        if (item case final Map<dynamic, dynamic> json) ?_profile(json),
  ];

  /// Adds a vault of [kind]; answers it.
  VaultProfile add(String kind, {String? database}) {
    final profile = VaultProfile(
      id: const Uuid().v4(),
      kind: kind,
      database: database,
    );
    _save([...state, profile]);
    return profile;
  }

  /// Replaces the profile of [profile]'s id.
  void change(VaultProfile profile) => _save([
    for (final other in state)
      if (other.id == profile.id) profile else other,
  ]);

  void remove(String id) => _save([
    for (final other in state)
      if (other.id != id) other,
  ]);

  void _save(List<VaultProfile> profiles) =>
      ref.read(settingsPropertiesProvider.notifier).updateProperty(
        vaultProfilesPath,
        [for (final profile in profiles) profile.toJson()],
      );
}

VaultProfile? _profile(Map<dynamic, dynamic> json) {
  try {
    return VaultProfile.fromJson(json.cast<String, dynamic>());
  } on Object {
    // Written by hand, wrongly: left out.
    return null;
  }
}

/// The vaults the user added, by their profile's id.
@riverpod
List<String> enabledVaults(Ref ref) => [
  for (final profile in ref.watch(vaultProfilesProvider)) profile.id,
];

/// The profile of [id], if it is still there.
@riverpod
VaultProfile? vaultProfile(Ref ref, String id) => ref
    .watch(vaultProfilesProvider)
    .where((profile) => profile.id == id)
    .firstOrNull;

/// Whether the vaults lock with the session.
@riverpod
bool vaultLockWithSession(Ref ref) =>
    ref.watch(jsonValueByPathProvider(vaultLockWithSessionPath)) == true;

/// The vault the Passwords card is adding, if it is: not listed until it is
/// signed in to or made.
@riverpod
class VaultBeingAdded extends _$VaultBeingAdded {
  @override
  String? build() => null;

  // A setter: Riverpod's own `state` is not to be set from outside.
  // ignore: avoid_setters_without_getters
  set id(String? id) => state = id;
}

/// The user's home folder: where a new database goes first, and where
/// KeePassXC says which database it opened last.
@riverpod
String? vaultHome(Ref ref) => switch (Platform.environment['HOME']) {
  final home? when home.isNotEmpty => home,
  _ => null,
};
