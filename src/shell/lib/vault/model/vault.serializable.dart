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

    /// The vault's entries are listed, and written, from the shell
    /// (`vault_entries`, `vault_save`).
    @Default(false) bool edit,

    /// The vault can be made from the shell (`vault_create`).
    @Default(false) bool create,

    /// The vault is synchronized with its manager on demand (`vault_sync`).
    @Default(false) bool sync,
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

    /// Its main web address, if it has one.
    @Default('') String url,

    /// It has a one-time code, which only the clipboard gets.
    @Default(false) bool hasTotp,
  }) = _VaultAccount;

  factory VaultAccount.fromJson(Map<String, dynamic> json) =>
      _$VaultAccountFromJson(json);
}

/// A vault's entries, as its manager's own application lists them.
@freezed
abstract class VaultListing with _$VaultListing {
  const factory VaultListing({
    @Default(<VaultAccount>[]) List<VaultAccount> accounts,

    /// Written by its own application only (a KeePass file of an older
    /// format): saving and deleting are refused.
    @Default(false) bool readOnly,
  }) = _VaultListing;

  factory VaultListing.fromJson(Map<String, dynamic> json) =>
      _$VaultListingFromJson(json);
}

/// An entry of a vault, without its password.
@freezed
abstract class VaultEntry with _$VaultEntry {
  const factory VaultEntry({
    required String id,
    required String title,
    @Default('') String userName,

    /// Its web addresses, the main one first.
    @Default(<String>[]) List<String> urls,
    @Default('') String notes,

    /// It has a password, which only the clipboard gets, or the user asking
    /// to see it.
    @Default(false) bool hasPassword,

    /// It has a one-time code, which only the clipboard gets.
    @Default(false) bool hasTotp,
  }) = _VaultEntry;

  factory VaultEntry.fromJson(Map<String, dynamic> json) =>
      _$VaultEntryFromJson(json);
}

/// An entry as the user wrote it: a new one without [id], its password kept
/// without [password].
class VaultEntryChange {
  const VaultEntryChange({
    required this.title,
    this.id,
    this.userName = '',
    this.password,
    this.urls = const [],
    this.notes = '',
  });

  final String? id;
  final String title;
  final String userName;
  final String? password;
  final List<String> urls;
  final String notes;

  Map<String, Object?> toJson() => {
    'id': ?id,
    'title': title,
    'userName': userName,
    'password': ?password,
    'urls': urls,
    'notes': notes,
  };
}

/// A field of an entry, copied or shown.
enum VaultField {
  userName('user_name'),
  password('password'),

  /// The one-time code of the moment.
  totp('totp');

  const VaultField(this.code);

  final String code;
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

  /// A character of the login has no key in the keyboard layout.
  notTypeable('not_typeable'),

  /// The window lost the keyboard while its login was typed, or never got it
  /// back.
  focusLeft('focus_left'),

  /// The user pressed a key while a login was typed.
  interrupted('interrupted'),

  /// Another login is being typed.
  busy('busy'),

  /// The window the accounts were listed for is gone.
  windowClosed('window_closed'),
  locked('locked'),

  /// The vault, or this entry, is written by its own application only.
  readOnly('read_only'),
  notFound('not_found'),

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
