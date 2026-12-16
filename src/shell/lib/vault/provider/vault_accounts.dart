import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/shared/util/no_retry.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/window/model/window_id.serializable.dart';

part 'vault_accounts.g.dart';

/// How long a text stays the same before it is searched.
const _searchDelay = Duration(milliseconds: 200);

/// The accounts of [provider] for the login tile [tile]'s page shows, once
/// the user asked for them; none while the vault is not open. Never asked
/// again by itself: the password manager may have asked its user, who said no.
@Riverpod(retry: noRetry)
Future<List<VaultAccount>> vaultPageAccounts(
  Ref ref,
  String provider,
  ApplicationTileId tile,
) async => _isReady(ref, provider)
    ? VaultRequests.pageAccounts(provider, tile, asked: true)
    : const [];

/// The accounts of [provider] matching [text], none while the vault is not
/// open.
@Riverpod(retry: noRetry)
Future<List<VaultAccount>> vaultSearch(
  Ref ref,
  String provider,
  String text,
) async {
  if (!_isReady(ref, provider)) {
    return const [];
  }
  await Future<void>.delayed(_searchDelay);
  return ref.mounted ? VaultRequests.search(provider, text) : const [];
}

/// [provider]'s entries matching [text], as its own application lists
/// them; none while the vault is not open.
@Riverpod(retry: noRetry)
Future<VaultListing> vaultEntries(Ref ref, String provider, String text) async {
  if (!_isReady(ref, provider)) {
    return const VaultListing();
  }
  if (text.isNotEmpty) {
    await Future<void>.delayed(_searchDelay);
    if (!ref.mounted) {
      return const VaultListing();
    }
  }
  return await VaultRequests.entries(provider, text);
}

/// [provider]'s entry [account], without its password.
@Riverpod(retry: noRetry)
Future<VaultEntry> vaultEntry(Ref ref, String provider, String account) {
  // Asked again once the vault opens again.
  _isReady(ref, provider);
  return VaultRequests.entry(provider, account);
}

/// Saves [entry] in [provider]'s vault, then lists the vault again.
Future<VaultEntry> saveVaultEntry(
  WidgetRef ref,
  String provider,
  VaultEntryChange entry,
) async {
  try {
    return await VaultRequests.save(provider, entry);
  } finally {
    _changed(ref);
  }
}

/// Deletes [account] from [provider]'s vault, then lists the vault again.
Future<void> deleteVaultEntry(
  WidgetRef ref,
  String provider,
  String account,
) async {
  try {
    await VaultRequests.delete(provider, account);
  } finally {
    _changed(ref);
  }
}

void _changed(WidgetRef ref) => ref
  ..invalidate(vaultEntriesProvider)
  ..invalidate(vaultEntryProvider)
  ..invalidate(vaultSearchProvider);

bool _isReady(Ref ref, String provider) => ref.watch(
  vaultsProvider.select(
    (vaults) => vaults[provider]?.status == VaultStatus.ready,
  ),
);
