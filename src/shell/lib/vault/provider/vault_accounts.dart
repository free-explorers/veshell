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

bool _isReady(Ref ref, String provider) => ref.watch(
  vaultsProvider.select(
    (vaults) => vaults[provider]?.status == VaultStatus.ready,
  ),
);
