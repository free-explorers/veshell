import 'package:freezed_annotation/freezed_annotation.dart';

part 'vault_profile.serializable.freezed.dart';
part 'vault_profile.serializable.g.dart';

/// A vault the user added, read by a provider of its own (`Profile` in
/// `src/embedder/vault/manager.rs`): a Bitwarden account or a KeePass file.
@freezed
abstract class VaultProfile with _$VaultProfile {
  // Nothing written of what a profile has not.
  // ignore: invalid_annotation_target
  @JsonSerializable(includeIfNull: false)
  const factory VaultProfile({
    /// Its name in the compositor's requests.
    required String id,

    /// Its provider: `bitwarden`, `keepass`.
    required String kind,

    /// The Bitwarden account signed in to, once it is.
    String? email,
    String? server,

    /// The KeePass database, and its key file if it has one.
    String? database,
    String? keyFile,
  }) = _VaultProfile;

  factory VaultProfile.fromJson(Map<String, dynamic> json) =>
      _$VaultProfileFromJson(json);
}
