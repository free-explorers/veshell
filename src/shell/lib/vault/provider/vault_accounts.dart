import 'dart:async';

import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/model/system_notification_category.dart';
import 'package:shell/notification/provider/system_notification_manager.dart';
import 'package:shell/shared/util/no_retry.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_account_list.dart';
import 'package:shell/vault/widget/vault_address_list.dart';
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

/// How many accounts the vaults have for [app], the application of the meta
/// window [window], as Web's tab says of a page's: null while only the
/// user's action can tell (a locked vault, or a manager that may ask them
/// something). Never asks the user anything.
@riverpod
Future<int?> vaultWindowAccountCount(Ref ref, String window, String app) async {
  final vaults = ref.watch(vaultsProvider);
  final counts = await Future.wait([
    for (final provider in ref.watch(enabledVaultsProvider))
      _windowAccountCount(ref, provider, vaults[provider], window, app),
  ]);
  final accounts = counts.fold(0, (sum, count) => sum + (count ?? 0));
  if (accounts > 0) {
    return accounts;
  }
  return counts.contains(null) ? null : 0;
}

/// How many accounts of [provider] [app] has, or null when only the user
/// can tell; none when its vault is of no use.
Future<int?> _windowAccountCount(
  Ref ref,
  String provider,
  Vault? known,
  String window,
  String app,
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
      Vault(status: VaultStatus.ready) => (await VaultRequests.windowAccounts(
        provider,
        window,
        app: app,
        asked: false,
      )).length,
      _ => 0,
    };
  } on PlatformException catch (error) {
    // Nothing is told while the session is locked: the user can, later.
    return error.code == 'session_locked' ? null : 0;
  }
}

/// Where tile [tile]'s tab is, for the accounts to type into its window to
/// attach below it, as Web's do below a page's tab.
@riverpod
LayerLink vaultTabLink(Ref ref, ApplicationTileId tile) => LayerLink();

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

  void toggle() => state = !state;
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

/// An entry found by search that filled a page of `site`, which the entry
/// does not name: the user is offered to add it.
typedef VaultSiteOffer = ({
  String provider,
  String account,
  String title,
  String site,
});

/// What a login that filled a tile says below its tab, in the shell's own
/// notifications: the site to add to its entry.
@Riverpod(keepAlive: true)
class VaultNotices extends _$VaultNotices {
  static const _siteKey = 'vault-site';
  static const _add = 'add';
  static const _notNow = 'not-now';

  @override
  void build() {}

  SystemNotificationManager get _notices =>
      ref.read(systemNotificationManagerProvider.notifier);

  AppLocalizations get _l10n => ref.read(shellLocalizationsProvider);

  /// Offers to add [offer]'s site to its entry, once the entry filled tile
  /// [tile]: it waits for an answer. [siteName] is what the user calls the
  /// site, when not its address: an application's name.
  void offerSite(
    ApplicationTileId tile,
    VaultSiteOffer offer, {
    String? siteName,
    String? error,
  }) {
    final l10n = _l10n;
    _notices.showForTile(
      tile,
      key: _siteKey,
      summary: l10n.vaultAddSite(
        siteName ?? vaultSiteLabel(offer.site),
        offer.title,
      ),
      body:
          error ??
          (vaultAddressApp(offer.site) == null
              ? l10n.vaultAddSiteDetail
              : l10n.vaultAddAppDetail),
      category: systemVaultSiteCategory,
      actions: [
        (key: _notNow, label: l10n.notNow),
        (key: _add, label: l10n.add),
      ],
      onAction: (action) {
        if (action == _add) {
          unawaited(_addSite(tile, offer, siteName));
        }
      },
    );
  }

  /// Writes the entry with the site after its addresses, the rest kept as it
  /// is; offered again with what failed.
  Future<void> _addSite(
    ApplicationTileId tile,
    VaultSiteOffer offer,
    String? siteName,
  ) async {
    try {
      final entry = await VaultRequests.entry(offer.provider, offer.account);
      final site = offer.site.toLowerCase();
      if (!entry.urls.any((url) => url.toLowerCase() == site)) {
        await VaultRequests.save(
          offer.provider,
          VaultEntryChange(
            id: entry.id,
            title: entry.title,
            userName: entry.userName,
            urls: [...entry.urls, offer.site],
            notes: entry.notes,
          ),
        );
      }
    } on PlatformException catch (exception) {
      offerSite(
        tile,
        offer,
        siteName: siteName,
        error: switch (VaultError.byCode(exception.code)) {
          VaultError.readOnly => _l10n.vaultEntryReadOnly,
          _ => _l10n.vaultCannotSave,
        },
      );
    } finally {
      // The site is offered its account at once.
      _invalidateLists(ref.invalidate);
    }
  }
}

void _changed(WidgetRef ref) => _invalidateLists(ref.invalidate);

void _invalidateLists(void Function(ProviderOrFamily provider) invalidate) =>
    <ProviderOrFamily>[
      vaultEntriesProvider,
      vaultEntryProvider,
      vaultSearchProvider,
      vaultPageAccountsProvider,
      vaultWindowAccountsProvider,
      vaultWindowAccountCountProvider,
      // Web's tab counts the accounts of the page.
      browserLoginNoticeProvider,
    ].forEach(invalidate);

bool _isReady(Ref ref, String provider) => ref.watch(
  vaultsProvider.select(
    (vaults) => vaults[provider]?.status == VaultStatus.ready,
  ),
);
