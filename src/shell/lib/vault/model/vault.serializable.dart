import 'package:freezed_annotation/freezed_annotation.dart';

part 'vault.serializable.freezed.dart';
part 'vault.serializable.g.dart';

/// What a password manager's vault is ready for.
@JsonEnum(fieldRename: FieldRename.snake)
enum VaultStatus {
  /// Its provider ended, or never answered.
  unavailable,
  notInstalled,
  notRunning,
  notSignedIn,
  locked,
  ready,
}

/// Who asks for the master password.
@JsonEnum(fieldRename: FieldRename.snake)
enum VaultUnlock {
  /// The password manager itself.
  manager,

  /// The shell, for the manager.
  password,
}

/// What a password manager can do (`Capabilities` in
/// `src/embedder/vault/contract.rs`).
@freezed
abstract class VaultCapabilities with _$VaultCapabilities {
  const factory VaultCapabilities({
    required VaultUnlock unlock,
    @Default(false) bool lock,
    @Default(false) bool search,
    @Default(false) bool totp,

    /// Looking for the accounts of a site may make the manager ask the user
    /// something: only once they asked for them.
    @JsonKey(name: 'find_may_ask') @Default(false) bool findMayAsk,
  }) = _VaultCapabilities;

  factory VaultCapabilities.fromJson(Map<String, dynamic> json) =>
      _$VaultCapabilitiesFromJson(json);
}

/// A password manager's vault, as the compositor knows it.
@freezed
abstract class Vault with _$Vault {
  const factory Vault({
    required VaultStatus status,
    VaultCapabilities? capabilities,
  }) = _Vault;

  factory Vault.fromJson(Map<String, dynamic> json) => _$VaultFromJson(json);
}

/// An account of a vault, without any secret.
@freezed
abstract class VaultAccount with _$VaultAccount {
  const factory VaultAccount({
    required String id,
    required String title,
    required String userName,
  }) = _VaultAccount;

  factory VaultAccount.fromJson(Map<String, dynamic> json) =>
      _$VaultAccountFromJson(json);
}

/// Why a request about a vault failed, by the compositor's error code.
enum VaultError {
  wrongPassword('wrong_password'),

  /// The user refused in the password manager.
  denied('denied'),

  /// The vault gives this account's user name only.
  protected('protected'),

  /// The page is no longer the one the account was chosen for.
  pageChanged('page_changed'),
  locked('locked'),
  failed('failed');

  const VaultError(this.code);

  final String code;

  static VaultError byCode(String code) =>
      values.firstWhere((error) => error.code == code, orElse: () => failed);
}
