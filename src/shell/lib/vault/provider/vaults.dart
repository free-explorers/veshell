import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/window/model/window_id.serializable.dart';

part 'vaults.g.dart';

final _log = Logger('Vaults');

/// The compositor's requests about the password managers
/// (`src/embedder/vault/manager.rs`), each naming its provider. None is
/// answered with a secret.
abstract final class VaultRequests {
  static const _channel = MethodChannel('platform', JSONMethodCodec());

  /// Turns [providers] on; the KeePass one reads [keePassDatabase], opened
  /// with [keePassKeyFile] if any.
  static Future<void> configure({
    required List<String> providers,
    required bool lockWithSession,
    String? keePassDatabase,
    String? keePassKeyFile,
  }) => _channel.invokeMethod<void>('vault_configure', {
    'providers': providers,
    'lockWithSession': lockWithSession,
    'keepass': {'database': keePassDatabase, 'keyFile': keePassKeyFile},
  });

  static Future<Vault> status(String provider) =>
      _vault('vault_status', {'provider': provider});

  /// Opens the vault, with its master [password] when the shell asks for it
  /// ([VaultUnlock.password]): given to the provider, and kept nowhere.
  static Future<Vault> unlock(String provider, {String? password}) =>
      _vault('vault_unlock', {'provider': provider, 'password': password});

  static Future<Vault> lock(String provider) =>
      _vault('vault_lock', {'provider': provider});

  /// Signs in to an account of [server] (its web address): with [step] once
  /// a [VaultSignIn] asked for it, each time with the master [password],
  /// given to the provider and kept nowhere.
  static Future<VaultSignIn> signIn(
    String provider, {
    required String server,
    required String email,
    required String password,
    VaultSignInStep? step,
  }) async => VaultSignIn.fromJson(
    (await _channel.invokeMapMethod<String, dynamic>('vault_sign_in', {
      'provider': provider,
      'server': server,
      'email': email,
      'password': password,
      'step': step?.toJson(),
    }))!,
  );

  /// Forgets the account, and its vault here.
  static Future<Vault> signOut(String provider) =>
      _vault('vault_sign_out', {'provider': provider});

  /// The accounts of the login [tile]'s page shows; [asked] when the user
  /// did something for it.
  static Future<List<VaultAccount>> pageAccounts(
    String provider,
    ApplicationTileId tile, {
    required bool asked,
  }) => _accounts('vault_page_accounts', {
    'provider': provider,
    'tileId': tile.uuid,
    'asked': asked,
  });

  static Future<List<VaultAccount>> search(String provider, String text) =>
      _accounts('vault_search', {'provider': provider, 'text': text});

  /// Fills the login [tile]'s page shows with [account], if it is still on
  /// [origin].
  static Future<void> fillPage(
    String provider,
    ApplicationTileId tile, {
    required String account,
    required String origin,
  }) => _channel.invokeMethod<void>('vault_fill_page', {
    'provider': provider,
    'tileId': tile.uuid,
    'account': account,
    'origin': origin,
  });

  static Future<Vault> _vault(
    String method,
    Map<String, Object?> arguments,
  ) async => Vault.fromJson(
    (await _channel.invokeMapMethod<String, dynamic>(method, arguments))!,
  );

  static Future<List<VaultAccount>> _accounts(
    String method,
    Map<String, Object?> arguments,
  ) async => [
    for (final account
        in await _channel.invokeListMethod<Map<Object?, Object?>>(
              method,
              arguments,
            ) ??
            const <Map<Object?, Object?>>[])
      VaultAccount.fromJson(account.cast<String, dynamic>()),
  ];
}

/// The vaults of the password managers turned on, by their provider's name,
/// once something asked for them: a provider starts at its first use.
@Riverpod(keepAlive: true)
class Vaults extends _$Vaults {
  @override
  IMap<String, Vault> build() {
    const channel = MethodChannel('veshell/vault', JSONMethodCodec());
    channel.setMethodCallHandler((call) async {
      if (call.method != 'vault_changed') {
        _log.warning('Unknown vault event: ${call.method}');
        return;
      }
      final arguments = (call.arguments as Map).cast<String, dynamic>();
      _set(arguments['provider'] as String, Vault.fromJson(arguments));
    });
    ref.onDispose(() => channel.setMethodCallHandler(null));
    Future<void> configure() => VaultRequests.configure(
      providers: ref.read(enabledVaultsProvider),
      lockWithSession: ref.read(vaultLockWithSessionProvider),
      keePassDatabase: ref.read(vaultKeePassDatabaseProvider),
      keePassKeyFile: ref.read(vaultKeePassKeyFileProvider),
    );
    // Another file: the provider reading the first one stops, and the one
    // reading the new file says how it is.
    void keePassChanged() => unawaited(
      configure()
          .then((_) async {
            if (ref.read(enabledVaultsProvider).contains('keepass')) {
              await refresh('keepass');
            }
          })
          .then<void>((_) {}, onError: (_) {}),
    );

    ref
      ..listen(enabledVaultsProvider, (_, providers) {
        state = state.removeWhere(
          (provider, _) => !providers.contains(provider),
        );
        unawaited(configure());
      })
      ..listen(vaultLockWithSessionProvider, (_, _) => unawaited(configure()))
      ..listen(vaultKeePassDatabaseProvider, (_, _) => keePassChanged())
      ..listen(vaultKeePassKeyFileProvider, (_, _) => keePassChanged());
    unawaited(configure());
    return const IMapConst({});
  }

  /// Asks for the status of [provider]'s vault.
  Future<Vault> refresh(String provider) =>
      _follow(provider, VaultRequests.status(provider));

  /// Opens [provider]'s vault; fails with a [PlatformException] of a
  /// [VaultError]'s code.
  Future<Vault> unlock(String provider, {String? password}) =>
      _follow(provider, VaultRequests.unlock(provider, password: password));

  Future<Vault> lock(String provider) =>
      _follow(provider, VaultRequests.lock(provider));

  /// A step of signing in to [provider]'s account; once done, its vault is
  /// asked for again. Fails as [unlock].
  Future<VaultSignIn> signIn(
    String provider, {
    required String server,
    required String email,
    required String password,
    VaultSignInStep? step,
  }) async {
    final answer = await VaultRequests.signIn(
      provider,
      server: server,
      email: email,
      password: password,
      step: step,
    );
    if (answer.next == VaultSignInNext.done) {
      await refresh(provider);
    }
    return answer;
  }

  Future<Vault> signOut(String provider) =>
      _follow(provider, VaultRequests.signOut(provider));

  Future<Vault> _follow(String provider, Future<Vault> answer) async {
    try {
      final vault = await answer;
      _set(provider, vault);
      return vault;
    } on PlatformException catch (error) {
      if (error.code == 'unavailable') {
        const vault = Vault(status: VaultStatus.unavailable);
        _set(provider, vault);
        return vault;
      }
      rethrow;
    }
  }

  /// An answer may come once its provider was turned off.
  void _set(String provider, Vault vault) {
    if (ref.mounted && ref.read(enabledVaultsProvider).contains(provider)) {
      state = state.add(provider, vault);
    }
  }
}
