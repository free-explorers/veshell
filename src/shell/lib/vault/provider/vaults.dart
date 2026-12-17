import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/window/model/window_id.serializable.dart';

part 'vaults.g.dart';

final _log = Logger('Vaults');

/// The compositor's requests about the password managers
/// (`src/embedder/vault/manager.rs`), each naming its provider. None is
/// answered with a secret but [reveal], which the user asks for.
abstract final class VaultRequests {
  static const _channel = MethodChannel('platform', JSONMethodCodec());

  /// The vaults the user added, each read by a provider of its own.
  static Future<void> configure({
    required List<VaultProfile> profiles,
    required bool lockWithSession,
  }) => _channel.invokeMethod<void>('vault_configure', {
    'profiles': [for (final profile in profiles) profile.toJson()],
    'lockWithSession': lockWithSession,
  });

  static Future<Vault> status(String provider) =>
      _vault('vault_status', {'provider': provider});

  /// Opens the vault, with its master [password] when the shell asks for it
  /// ([VaultUnlock.password]): given to the provider, and kept nowhere.
  static Future<Vault> unlock(String provider, {String? password}) =>
      _vault('vault_unlock', {'provider': provider, 'password': password});

  /// Makes the vault, empty, opened with its master [password] (a new KeePass
  /// file, where its profile names one): given to the provider, and kept
  /// nowhere.
  static Future<Vault> create(String provider, {required String password}) =>
      _vault('vault_create', {'provider': provider, 'password': password});

  static Future<Vault> lock(String provider) =>
      _vault('vault_lock', {'provider': provider});

  /// Synchronizes the open vault with its manager now: answers once done.
  static Future<Vault> sync(String provider) =>
      _vault('vault_sync', {'provider': provider});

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

  /// Forgets the profile the user removes: what its provider kept here is
  /// deleted, whether it could sign out or not.
  static Future<void> forget(String provider) =>
      _channel.invokeMethod('vault_forget', {'provider': provider});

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
    bool isCode = false,
  }) => _channel.invokeMethod<void>('vault_fill_page', {
    'provider': provider,
    'tileId': tile.uuid,
    'account': account,
    'origin': origin,
    if (isCode) 'isCode': true,
  });

  /// The accounts of [app] (`app://` and its desktop file's id), the
  /// application of the meta window [window].
  static Future<List<VaultAccount>> windowAccounts(
    String provider,
    String window, {
    required String app,
    required bool asked,
  }) => _accounts('vault_window_accounts', {
    'provider': provider,
    'windowId': window,
    'app': app,
    'asked': asked,
  });

  /// Types [account]'s login into the meta window [window] as key presses,
  /// once it has the keyboard; done when they are all sent.
  static Future<void> fillWindow(
    String provider,
    String window, {
    required String account,
    required String app,
  }) => _channel.invokeMethod<void>('vault_fill_window', {
    'provider': provider,
    'windowId': window,
    'account': account,
    'app': app,
  });

  /// [provider]'s entries matching [text], as its own application lists
  /// them.
  static Future<VaultListing> entries(String provider, String text) async =>
      VaultListing.fromJson(
        (await _channel.invokeMapMethod<String, dynamic>('vault_entries', {
          'provider': provider,
          'text': text,
        }))!,
      );

  static Future<VaultEntry> entry(String provider, String account) =>
      _entry('vault_entry', {'provider': provider, 'account': account});

  /// Saves [entry]: its password, if it is changed, given to the provider
  /// and kept nowhere.
  static Future<VaultEntry> save(String provider, VaultEntryChange entry) =>
      _entry('vault_save', {'provider': provider, 'entry': entry.toJson()});

  /// Deletes [account] (to the vault's trash, if it has one).
  static Future<Vault> delete(String provider, String account) =>
      _vault('vault_delete', {'provider': provider, 'account': account});

  /// Puts [account]'s [field] on the clipboard, which the compositor empties
  /// after a while: the shell never sees it.
  static Future<void> copy(String provider, String account, VaultField field) =>
      _channel.invokeMethod<void>('vault_copy', {
        'provider': provider,
        'account': account,
        'field': field.code,
      });

  /// [account]'s [field] itself, once the user asked to see it: shown, and
  /// kept nowhere.
  static Future<String> reveal(
    String provider,
    String account,
    VaultField field,
  ) async =>
      (await _channel.invokeMethod<String>('vault_reveal', {
        'provider': provider,
        'account': account,
        'field': field.code,
      })) ??
      '';

  static Future<VaultEntry> _entry(
    String method,
    Map<String, Object?> arguments,
  ) async => VaultEntry.fromJson(
    (await _channel.invokeMapMethod<String, dynamic>(method, arguments))!,
  );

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

/// The vaults the user added, by their profile's id, once something asked
/// for them: a provider starts at its first use. A request's `provider` is
/// a profile's id.
@Riverpod(keepAlive: true)
class Vaults extends _$Vaults {
  @override
  IMap<String, Vault> build() {
    const channel = MethodChannel('veshell/vault', JSONMethodCodec());
    channel.setMethodCallHandler((call) async {
      final arguments = (call.arguments as Map).cast<String, dynamic>();
      switch (call.method) {
        case 'vault_changed':
          _set(arguments['provider'] as String, Vault.fromJson(arguments));
        case 'vault_password_field':
          ref.read(vaultPasswordFieldProvider.notifier).window =
              arguments['window'] as MetaWindowId?;
        default:
          _log.warning('Unknown vault event: ${call.method}');
      }
    });
    ref.onDispose(() => channel.setMethodCallHandler(null));
    Future<void> configure() => VaultRequests.configure(
      profiles: ref.read(vaultProfilesProvider),
      lockWithSession: ref.read(vaultLockWithSessionProvider),
    );

    ref
      ..listen(vaultProfilesProvider, (before, profiles) {
        final ids = {for (final profile in profiles) profile.id};
        state = state.removeWhere((id, _) => !ids.contains(id));
        // A profile changed (another file): its provider stops, and the one
        // reading the new settings says how it is.
        final changed = [
          for (final profile in profiles)
            if (before?.any((old) => old.id == profile.id && old != profile) ??
                false)
              profile.id,
        ];
        unawaited(
          configure()
              .then((_) => Future.wait(changed.map(refresh)))
              .then<void>((_) {}, onError: (_) {}),
        );
      })
      ..listen(vaultLockWithSessionProvider, (_, _) => unawaited(configure()));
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

  /// Makes [provider]'s vault; fails as [unlock].
  Future<Vault> create(String provider, {required String password}) =>
      _follow(provider, VaultRequests.create(provider, password: password));

  Future<Vault> lock(String provider) =>
      _follow(provider, VaultRequests.lock(provider));

  /// Synchronizes [provider]'s vault now; fails as [unlock].
  Future<Vault> sync(String provider) =>
      _follow(provider, VaultRequests.sync(provider));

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
      // The account names the profile.
      final profiles = ref.read(vaultProfilesProvider.notifier);
      if (ref.read(vaultProfileProvider(provider)) case final profile?) {
        profiles.change(profile.copyWith(email: email, server: server));
      }
      await refresh(provider);
    }
    return answer;
  }

  Future<Vault> signOut(String provider) =>
      _follow(provider, VaultRequests.signOut(provider));

  Future<void> forget(String provider) => VaultRequests.forget(provider);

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

/// The window whose password field has the keyboard, as its application
/// says through text-input, if one does.
@Riverpod(keepAlive: true)
class VaultPasswordField extends _$VaultPasswordField {
  @override
  // The compositor tells it on the vaults' channel, heard while the vaults
  // are.
  MetaWindowId? build() => null;

  // The state is the getter.
  // ignore: avoid_setters_without_getters
  set window(MetaWindowId? window) => state = window;
}

/// How many accounts [provider] has for what [count] counts, asking its
/// user nothing: null when only the user's action can tell (a locked vault,
/// or a manager that may ask them something); none when its vault is of no
/// use. [known] is what is known of the vault.
Future<int?> vaultAccountCount(
  Ref ref,
  String provider,
  Vault? known,
  Future<int> Function() count,
) async {
  try {
    // One not running may have been started since.
    final vault = switch (known) {
      Vault(status: VaultStatus.locked || VaultStatus.ready) => known,
      _ => await ref.read(vaultsProvider.notifier).refresh(provider),
    };
    return switch (vault) {
      Vault(status: VaultStatus.locked) ||
      Vault(
        status: VaultStatus.ready,
        capabilities: VaultCapabilities(findMayAsk: true),
      ) => null,
      Vault(status: VaultStatus.ready) => await count(),
      _ => 0,
    };
  } on PlatformException catch (error) {
    // Nothing is told while the session is locked: the user can, later.
    return error.code == 'session_locked' ? null : 0;
  }
}

/// The accounts of several vaults, [counts]: null when none has one and
/// one may only by the user's action.
int? sumVaultAccountCounts(List<int?> counts) {
  final accounts = counts.fold(0, (sum, count) => sum + (count ?? 0));
  if (accounts > 0) {
    return accounts;
  }
  return counts.contains(null) ? null : 0;
}
