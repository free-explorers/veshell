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

/// The accounts of [provider] for [app] (`app://` and its desktop file's id),
/// the application of the meta window [window], as [vaultPageAccounts].
@Riverpod(retry: noRetry)
Future<List<VaultAccount>> vaultWindowAccounts(
  Ref ref,
  String provider,
  String window,
  String app,
) async => _isReady(ref, provider)
    ? VaultRequests.windowAccounts(provider, window, app: app, asked: true)
    : const [];

/// The vault tile [tile]'s accounts list is asked to create a login in, by
/// the accounts below a field that has none; null once the list took it.
/// Kept until then: the list opens after the request.
@Riverpod(keepAlive: true)
class VaultNewLogin extends _$VaultNewLogin {
  @override
  String? build(ApplicationTileId tile) => null;

  // A named method reads better at the call site than a setter.
  // ignore: use_setters_to_change_properties
  void ask(String provider) => state = provider;

  void clear() => state = null;
}

/// Whether tile [tile] shows the accounts to type into its window.
@riverpod
class VaultWindowLoginList extends _$VaultWindowLoginList {
  @override
  bool build(ApplicationTileId tile) => false;

  void show() => state = true;

  void hide() => state = false;
}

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

/// Adds [site] to [provider]'s entry [account], kept as it is otherwise,
/// then lists the vault again; nothing when the entry has it already.
Future<void> addVaultEntrySite(
  WidgetRef ref,
  String provider,
  String account,
  String site,
) async {
  final entry = await VaultRequests.entry(provider, account);
  if (entry.urls.any((url) => url.toLowerCase() == site.toLowerCase())) {
    return;
  }
  await saveVaultEntry(
    ref,
    provider,
    VaultEntryChange(
      id: entry.id,
      title: entry.title,
      userName: entry.userName,
      urls: [...entry.urls, site],
      notes: entry.notes,
    ),
  );
}

/// An entry found by search that filled a page of `site`, which the entry
/// does not name: the user is offered to add it.
typedef VaultSiteOffer = ({
  String provider,
  String account,
  String title,
  String site,
});

/// The site tile [tile] offers to add to an entry, once one found by search
/// filled its page; null once answered.
@riverpod
class VaultSiteOfferState extends _$VaultSiteOfferState {
  @override
  VaultSiteOffer? build(ApplicationTileId tile) => null;

  // A named method reads better at the call site than a setter.
  // ignore: use_setters_to_change_properties
  void offer(VaultSiteOffer offer) => state = offer;

  void dismiss() => state = null;
}

void _changed(WidgetRef ref) => ref
  ..invalidate(vaultEntriesProvider)
  ..invalidate(vaultEntryProvider)
  ..invalidate(vaultSearchProvider)
  ..invalidate(vaultPageAccountsProvider)
  ..invalidate(vaultWindowAccountsProvider);

bool _isReady(Ref ref, String provider) => ref.watch(
  vaultsProvider.select(
    (vaults) => vaults[provider]?.status == VaultStatus.ready,
  ),
);
