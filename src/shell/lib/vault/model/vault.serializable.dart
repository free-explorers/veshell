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

    /// The shell signs in to the account (`vault_sign_in`).
    @JsonKey(name: 'sign_in') @Default(false) bool signIn,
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

/// Where signing in to a password manager's account stands.
@JsonEnum(fieldRename: FieldRename.snake)
enum VaultSignInNext {
  /// Signed in: the vault is in the answer's status.
  done,

  /// The account asks for a second step, in one of the answer's methods.
  secondStep,

  /// The second step's code was sent by e-mail.
  emailSent,

  /// The server verifies this new device: it sent a code by e-mail.
  newDeviceCode,
}

/// A way to give the second step's code.
enum VaultMethod {
  @JsonValue('authenticator')
  authenticator,
  @JsonValue('email')
  email,

  /// The code a YubiKey types.
  @JsonValue('yubikey')
  yubiKey,
}

/// The answer of a step of signing in (`SignIn` in
/// `src/embedder/vault/contract.rs`).
@freezed
abstract class VaultSignIn with _$VaultSignIn {
  const factory VaultSignIn({
    required VaultSignInNext next,
    VaultStatus? status,
    @Default(<VaultMethod>[]) List<VaultMethod> methods,
  }) = _VaultSignIn;

  factory VaultSignIn.fromJson(Map<String, dynamic> json) =>
      _$VaultSignInFromJson(json);
}

/// What signing in needs next, as a [VaultSignIn] asked (`SignInStep` in
/// `src/embedder/vault/contract.rs`).
sealed class VaultSignInStep {
  const VaultSignInStep();

  Map<String, Object?> toJson();
}

/// Asks for the second step's code to be sent by e-mail.
final class VaultSendEmail extends VaultSignInStep {
  const VaultSendEmail();

  @override
  Map<String, Object?> toJson() => {'kind': 'send_email'};
}

/// The second step's [code], by [method].
final class VaultCode extends VaultSignInStep {
  const VaultCode(this.method, this.code);

  final VaultMethod method;
  final String code;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'code',
    'method': _$VaultMethodEnumMap[method],
    'code': code,
  };
}

/// The [code] the server sent by e-mail to verify a new device.
final class VaultNewDeviceCode extends VaultSignInStep {
  const VaultNewDeviceCode(this.code);

  final String code;

  @override
  Map<String, Object?> toJson() => {'kind': 'new_device_code', 'code': code};
}

/// Why a request about a vault failed, by the compositor's error code.
enum VaultError {
  wrongPassword('wrong_password'),

  /// The second step's code, or a new device's, is wrong or too old.
  wrongCode('wrong_code'),

  /// The user refused in the password manager.
  denied('denied'),

  /// The vault gives this account's user name only.
  protected('protected'),

  /// The page is no longer the one the account was chosen for.
  pageChanged('page_changed'),
  locked('locked'),

  /// The provider cannot do this (a second step it does not offer).
  unsupported('unsupported'),

  /// Something given is not usable, such as a server's address.
  badRequest('bad_request'),

  /// The password manager, or its server, does not answer.
  unavailable('unavailable'),
  failed('failed');

  const VaultError(this.code);

  final String code;

  static VaultError byCode(String code) =>
      values.firstWhere((error) => error.code == code, orElse: () => failed);
}
