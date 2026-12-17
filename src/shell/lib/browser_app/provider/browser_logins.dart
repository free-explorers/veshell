import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/window/model/window_id.serializable.dart';

part 'browser_logins.g.dart';

/// The site (`https://example.org`) of the login Browser tile `windowId`'s
/// page shows, while the user has a vault; empty otherwise.
@riverpod
String browserLoginSite(Ref ref, ApplicationTileId windowId) =>
    ref.watch(enabledVaultsProvider).isEmpty
    ? ''
    : ref.watch(
        browserPageStateProvider(
          windowId,
        ).select((page) => page?.loginOrigin ?? ''),
      );

/// Whether the login Browser tile `windowId`'s page shows asks a one-time
/// code, not a user name and a password: only the accounts that have one are
/// offered, to fill it.
@riverpod
bool browserLoginIsCode(Ref ref, ApplicationTileId windowId) => ref.watch(
  browserPageStateProvider(
    windowId,
  ).select((page) => page?.loginIsCode ?? false),
);

/// What a page's tab says of its login: on [site], how many accounts there
/// are, or null while only the user's action can tell (a locked vault, or a
/// manager that may ask them something).
typedef BrowserLoginNotice = ({String site, int? accounts});

/// What Browser tile [windowId]'s tab says of the login its page shows, if
/// anything. Never asks the user anything.
@riverpod
Future<BrowserLoginNotice?> browserLoginNotice(
  Ref ref,
  ApplicationTileId windowId,
) async {
  final site = ref.watch(browserLoginSiteProvider(windowId));
  if (site.isEmpty) {
    return null;
  }
  final providers = ref.watch(enabledVaultsProvider);
  final vaults = ref.watch(vaultsProvider);
  final isCode = ref.watch(browserLoginIsCodeProvider(windowId));
  final results = await Future.wait([
    for (final provider in providers)
      _accounts(ref, windowId, provider, vaults[provider], isCode: isCode),
  ]);
  final accounts = results.fold(0, (sum, count) => sum + (count ?? 0));
  if (accounts > 0) {
    return (site: site, accounts: accounts);
  }
  return results.contains(null) ? (site: site, accounts: null) : null;
}

/// How many accounts of [provider] the page has, those with a one-time code
/// when it asks one ([isCode]), or null when only the user can tell; none
/// when its vault is of no use.
Future<int?> _accounts(
  Ref ref,
  ApplicationTileId windowId,
  String provider,
  Vault? known, {
  required bool isCode,
}) async {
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
      Vault(status: VaultStatus.ready) => (await VaultRequests.pageAccounts(
        provider,
        windowId,
        asked: false,
      )).where((account) => !isCode || account.hasTotp).length,
      _ => 0,
    };
  } on PlatformException catch (error) {
    // Nothing is told while the session is locked: the user can, later.
    return error.code == 'session_locked' ? null : 0;
  }
}

/// Whether Browser tile [windowId] shows the accounts to fill its page's
/// login with: closed as the page stops showing one.
@riverpod
class BrowserLoginList extends _$BrowserLoginList {
  @override
  bool build(ApplicationTileId windowId) {
    ref.listen(browserLoginSiteProvider(windowId), (previous, next) {
      if (previous != next) {
        state = false;
      }
    });
    return false;
  }

  void show() => state = true;

  void hide() => state = false;

  void toggle() => state = !state;
}

/// The login field of Browser tile [windowId]'s page the user clicked in, for
/// the accounts below it ([BrowserLoginFieldMessage]); null when there is
/// none, or once the user chose or dismissed them.
@riverpod
class BrowserLoginFieldState extends _$BrowserLoginFieldState {
  @override
  BrowserLoginField? build(ApplicationTileId windowId) {
    final subscription = ref.watch(browserEventsProvider).listen((event) {
      if (event case BrowserLoginFieldMessage(
        :final tileId,
        :final field,
      ) when tileId == windowId.uuid) {
        state = field;
      }
    });
    ref
      ..onDispose(subscription.cancel)
      ..listen(browserLoginSiteProvider(windowId), (previous, next) {
        if (previous != next) {
          state = null;
        }
      });
    return null;
  }

  /// Until the user clicks in a field again.
  void dismiss() => state = null;
}
