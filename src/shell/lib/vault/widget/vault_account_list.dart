import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/provider/browser_asks.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_account_icon.dart';
import 'package:shell/vault/widget/vault_copy_code_button.dart';
import 'package:shell/vault/widget/vault_login_form.dart';
import 'package:shell/vault/widget/vault_unlock_field.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The accounts of the user's password managers for [site], whose login tile
/// [tile]'s page shows, then those matching what is typed: the arrows select
/// one, Enter or a click fills the page with it, Escape closes ([onClose]).
/// A locked vault is opened here.
///
/// With a [window], the accounts are those of its application, [site] being
/// `app://` and its desktop file's id, and the login is typed into it as key
/// presses, once [onType] gave it the keyboard back.
class VaultAccountList extends HookConsumerWidget {
  const VaultAccountList({
    required this.tile,
    required this.site,
    required this.onClose,
    this.window,
    this.siteName,
    this.onType,
    super.key,
  });

  final ApplicationTileId tile;
  final String site;
  final VoidCallback onClose;

  /// The meta window the login is typed into, instead of the page.
  final String? window;

  /// What the user calls [site], when not its address: an application's name.
  final String? siteName;

  /// Gives [window] the keyboard back, for its login to be typed.
  final VoidCallback? onType;

  static const double width = 400;
  static const double _maxHeight = 360;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final profiles = {
      for (final profile in ref.watch(vaultProfilesProvider))
        profile.id: profile,
    };
    final providers = profiles.keys.toList();
    final vaults = ref.watch(vaultsProvider);
    final search = useTextEditingController();
    final searchFocus = useFocusNode();
    final panelFocus = useFocusNode();
    final text = useListenableSelector(search, () => search.text.trim());
    final selected = useState(0);
    final filling = useState<(String, String)?>(null);
    final message = useState<String?>(null);
    // The vault a new login is being created in.
    final creating = useState<String?>(null);
    // With several vaults, the list starts with them: the one chosen shows
    // its accounts, or what opens it.
    final isDeep = providers.length > 1;
    final opened = useState<String?>(null);
    final vaultSelected = useState<int?>(null);
    final asked = ref.watch(vaultNewLoginProvider(tile));
    // The page asks a one-time code: the accounts that have one fill it.
    final isCode =
        window == null && ref.watch(browserLoginIsCodeProvider(tile));
    useEffect(() {
      if (asked != null) {
        opened.value = asked;
        creating.value = asked;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            ref.read(vaultNewLoginProvider(tile).notifier).clear();
          }
        });
      }
      return null;
    }, [asked]);

    // One not running may have been started since.
    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) {
          return;
        }
        for (final provider in providers) {
          if (ref.read(vaultsProvider)[provider]?.status
              case VaultStatus.ready || VaultStatus.locked) {
            continue;
          }
          unawaited(
            ref
                .read(vaultsProvider.notifier)
                .refresh(provider)
                .then<void>((_) {}, onError: (_) {}),
          );
        }
      });
      return null;
    }, const []);
    useEffect(() {
      selected.value = 0;
      return null;
    }, [text]);

    // The vaults shown: all of a single one, else the one chosen.
    final shown = isDeep
        ? [
            if (opened.value case final provider?
                when profiles.containsKey(provider))
              provider,
          ]
        : providers;
    final isTop = isDeep && shown.isEmpty;
    final isAnyReady = shown.any(
      (provider) => vaults[provider]?.status == VaultStatus.ready,
    );
    // Asked for rather than `autofocus`, which leaves the keyboard to the page
    // that has it. A field of a locked vault takes it after the panel.
    useEffect(() {
      (isAnyReady ? searchFocus : panelFocus).requestFocus();
      return null;
    }, [isAnyReady, isTop]);
    final accounts = {
      for (final provider in providers)
        if (vaults[provider]?.status == VaultStatus.ready)
          provider: _accounts(
            ref,
            provider,
            text,
            canSearch: vaults[provider]?.capabilities?.search ?? false,
            isCode: isCode,
          ),
    };
    // A vault that has no account for the site offers to create one.
    bool canCreate(String provider) =>
        !isCode &&
        text.isEmpty &&
        site.isNotEmpty &&
        (vaults[provider]?.capabilities?.edit ?? false) &&
        (accounts[provider]?.value?.isEmpty ?? false);
    // In the order they are shown in, for the keyboard: an account, or the
    // creation of one (null).
    final choices = <(String, VaultAccount?)>[
      for (final MapEntry(key: provider, value: found) in accounts.entries)
        if (shown.contains(provider)) ...[
          for (final account in found.value ?? const <VaultAccount>[])
            (provider, account),
          if (canCreate(provider)) (provider, null),
        ],
    ];
    final current = choices.isEmpty
        ? -1
        : selected.value.clamp(0, choices.length - 1);
    // On the vaults: the first that has an account for the site, else the
    // first.
    // Read when a key comes, which may be before the list is built again.
    int vaultIndex() =>
        vaultSelected.value ??
        math.max(
          0,
          providers.indexWhere(
            (provider) => accounts[provider]?.value?.isNotEmpty ?? false,
          ),
        );

    // Once the list is built again: its search field may come back.
    void focusList() => WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) {
        (isAnyReady ? searchFocus : panelFocus).requestFocus();
      }
    });

    Future<void> fill(
      String provider,
      VaultAccount account, {
      bool isNew = false,
    }) async {
      if (filling.value != null) {
        return;
      }
      filling.value = (provider, account.id);
      message.value = null;
      // Found by search rather than for the site: once it filled the page,
      // the user is offered to add the site to the entry.
      final capabilities = vaults[provider]?.capabilities;
      // A private page's site is not written anywhere.
      final isPrivate =
          window == null &&
          ref.read(browserAsksProvider.notifier).isPrivate(tile.uuid);
      final isFound =
          !isNew &&
              !isCode &&
              !isPrivate &&
              text.isNotEmpty &&
              site.isNotEmpty &&
              (capabilities?.search ?? false) &&
              (capabilities?.edit ?? false)
          ? _targetAccounts(provider, asked: false).then(
              (accounts) => !accounts.any((other) => other.id == account.id),
              onError: (Object _) => false,
            )
          : Future.value(false);
      // Said below the tab, after the list closed.
      final notices = ref.read(vaultNoticesProvider.notifier);
      try {
        if (window case final window?) {
          onType?.call();
          await VaultRequests.fillWindow(provider, window, account: account.id);
        } else {
          await VaultRequests.fillPage(
            provider,
            tile,
            account: account.id,
            origin: site,
            isCode: isCode,
          );
        }
        if (await isFound) {
          notices.offerSite(tile, (
            provider: provider,
            account: account.id,
            title: account.title,
            site: site,
          ), siteName: siteName);
        }
        if (context.mounted) {
          filling.value = null;
          onClose();
        }
      } on PlatformException catch (error) {
        if (context.mounted) {
          filling.value = null;
          message.value = _errorLabel(
            l10n,
            vaultName(profiles[provider]),
            VaultError.byCode(error.code),
          );
          // Created: the list shows it, to fill it again.
          creating.value = null;
          // The window had the keyboard for its login; the form, for a new
          // one.
          focusList();
        }
      }
    }

    void move(int by) {
      if (isTop) {
        vaultSelected.value = (vaultIndex() + by) % providers.length;
        return;
      }
      if (choices.isNotEmpty) {
        selected.value = (current + by) % choices.length;
      }
    }

    // Only a vault that is open and can be written; the site known.
    final creatingIn = switch (creating.value) {
      final provider?
          when site.isNotEmpty &&
              vaults[provider]?.status == VaultStatus.ready &&
              (vaults[provider]?.capabilities?.edit ?? false) =>
        provider,
      _ => null,
    };

    // A vault with a single account for the site fills it at once.
    void openVault(String provider) {
      if (accounts[provider]?.value case [final account]) {
        unawaited(fill(provider, account));
        return;
      }
      search.clear();
      selected.value = 0;
      message.value = null;
      opened.value = provider;
    }

    void back() {
      search.clear();
      creating.value = null;
      message.value = null;
      // The panel takes the keyboard back: see the effect above.
      opened.value = null;
    }

    var index = 0;
    Widget section(String provider) {
      final vault = vaults[provider];
      final found = accounts[provider];
      final name = vaultName(profiles[provider]);
      if (vault == null || (found != null && found.isLoading)) {
        return const Padding(
          padding: EdgeInsets.all(16),
          child: LinearProgressIndicator(),
        );
      }
      if (vault.status == VaultStatus.locked) {
        return VaultUnlockField(
          provider: provider,
          unlock: vault.capabilities?.unlock ?? VaultUnlock.manager,
          autofocus: !isAnyReady,
        );
      }
      if (found == null) {
        return ListTile(
          leading: const ShellIcon(MdiIcons.keyAlertOutline),
          title: Text(vaultStatusLabel(l10n, profiles[provider], vault.status)),
        );
      }
      if (found.hasError) {
        final error = found.error;
        return ListTile(
          leading: const ShellIcon(MdiIcons.keyAlertOutline),
          title: Text(
            _errorLabel(
              l10n,
              name,
              error is PlatformException
                  ? VaultError.byCode(error.code)
                  : VaultError.failed,
            ),
          ),
        );
      }
      final matches = found.value ?? const <VaultAccount>[];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (matches.isEmpty)
            ListTile(
              title: Text(switch ((text.isEmpty, isCode)) {
                (true, false) => l10n.vaultNoAccount(
                  siteName ?? vaultSiteLabel(site),
                ),
                (true, true) => l10n.vaultNoCodeAccount(vaultSiteLabel(site)),
                (false, _) => l10n.vaultNoMatch,
              }),
            ),
          for (final account in matches)
            _AccountRow(
              key: ValueKey((provider, account.id)),
              account: account,
              isSelected: index++ == current,
              isBusy: filling.value == (provider, account.id),
              onTap: () => unawaited(fill(provider, account)),
              onCopyCode: account.hasTotp
                  ? () => VaultRequests.copy(
                      provider,
                      account.id,
                      VaultField.totp,
                    )
                  : null,
            ),
          if (canCreate(provider))
            ListTile(
              key: ValueKey((provider, 'create')),
              selected: index++ == current,
              selectedTileColor: colors.secondaryContainer,
              leading: const ShellIcon(MdiIcons.accountPlusOutline),
              title: Text(l10n.vaultCreateLogin),
              onTap: () => creating.value = provider,
            ),
        ],
      );
    }

    return Material(
      elevation: 3,
      color: colors.surfaceContainer,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(4),
      // Enter is the fields': see `BrowserAddressField`.
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter):
              DoNothingAndStopPropagationTextIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter):
              DoNothingAndStopPropagationTextIntent(),
        },
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): isDeep && !isTop
                ? back
                : onClose,
            if (isTop) ...{
              const SingleActivator(LogicalKeyboardKey.enter): () =>
                  openVault(providers[vaultIndex()]),
              const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
                  openVault(providers[vaultIndex()]),
            },
            if (creatingIn == null) ...{
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  move(1),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () => move(-1),
            },
          },
          // Escape closes it without a field to type in, too.
          child: Focus(
            focusNode: panelFocus,
            child: creatingIn != null
                ? VaultLoginForm(
                    key: ValueKey(creatingIn),
                    provider: creatingIn,
                    site: site,
                    siteName: siteName ?? vaultSiteLabel(site),
                    onCancel: () {
                      creating.value = null;
                      focusList();
                    },
                    header: isDeep
                        ? _VaultHeader(
                            profile: profiles[creatingIn],
                            onBack: back,
                          )
                        : null,
                    onSaved: (entry) => unawaited(
                      fill(
                        creatingIn,
                        VaultAccount(
                          id: entry.id,
                          title: entry.title,
                          userName: entry.userName,
                        ),
                        isNew: true,
                      ),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isDeep && !isTop)
                        _VaultHeader(
                          profile: profiles[shown.single],
                          onBack: back,
                        ),
                      if (isAnyReady)
                        TextField(
                          key: const ValueKey('search'),
                          controller: search,
                          focusNode: searchFocus,
                          autocorrect: false,
                          onEditingComplete: () {},
                          onSubmitted: (_) {
                            if (current >= 0) {
                              switch (choices[current]) {
                                case (final provider, final account?):
                                  unawaited(fill(provider, account));
                                case (final provider, null):
                                  creating.value = provider;
                              }
                            }
                          },
                          decoration: InputDecoration(
                            hintText: l10n.search,
                            prefixIcon: const ShellIcon(MdiIcons.magnify),
                            // The list's header, as a menu's.
                            filled: false,
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 14,
                            ),
                          ),
                        ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxHeight: _maxHeight,
                        ),
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isTop)
                                for (final (i, provider) in providers.indexed)
                                  _VaultRow(
                                    profile: profiles[provider],
                                    vault: vaults[provider],
                                    accounts: accounts[provider],
                                    isSelected: i == vaultIndex(),
                                    isBusy: filling.value?.$1 == provider,
                                    onTap: () => openVault(provider),
                                  )
                              else
                                for (final provider in shown) section(provider),
                            ],
                          ),
                        ),
                      ),
                      if (message.value case final message?)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                          child: Text(
                            message,
                            style: TextStyle(color: colors.error),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  /// What [provider] has for the page, or for [text]: searched by the
  /// manager when it can, else among the page's; only those with a one-time
  /// code when the page asks one ([isCode]).
  AsyncValue<List<VaultAccount>> _accounts(
    WidgetRef ref,
    String provider,
    String text, {
    required bool canSearch,
    required bool isCode,
  }) {
    final found = _found(ref, provider, text, canSearch: canSearch);
    return isCode
        ? found.whenData(
            (accounts) => [
              for (final account in accounts)
                if (account.hasTotp) account,
            ],
          )
        : found;
  }

  AsyncValue<List<VaultAccount>> _found(
    WidgetRef ref,
    String provider,
    String text, {
    required bool canSearch,
  }) {
    if (text.isNotEmpty && canSearch) {
      return ref.watch(vaultSearchProvider(provider, text));
    }
    // An application without a desktop file is in no entry.
    if (window != null && site.isEmpty) {
      return const AsyncValue.data([]);
    }
    final accounts = ref.watch(
      window == null
          ? vaultPageAccountsProvider(provider, tile)
          : vaultWindowAccountsProvider(provider, window!, site),
    );
    final needle = text.toLowerCase();
    return needle.isEmpty
        ? accounts
        : accounts.whenData(
            (accounts) => [
              for (final account in accounts)
                if (account.title.toLowerCase().contains(needle) ||
                    account.userName.toLowerCase().contains(needle))
                  account,
            ],
          );
  }

  /// The accounts of the page, or of the window's application.
  Future<List<VaultAccount>> _targetAccounts(
    String provider, {
    required bool asked,
  }) => switch (window) {
    null => VaultRequests.pageAccounts(provider, tile, asked: asked),
    _ when site.isEmpty => Future.value(const []),
    final window => VaultRequests.windowAccounts(
      provider,
      window,
      app: site,
      asked: asked,
    ),
  };
}

/// [site] without its scheme, as the user knows it.
String vaultSiteLabel(String site) {
  final start = site.indexOf('://');
  return site.substring(math.max(0, start < 0 ? 0 : start + 3));
}

String _errorLabel(AppLocalizations l10n, String name, VaultError error) =>
    switch (error) {
      VaultError.denied => l10n.vaultDenied(name),
      VaultError.protected => l10n.vaultProtected(name),
      VaultError.pageChanged => l10n.vaultPageChanged,
      VaultError.notTypeable => l10n.vaultNotTypeable,
      VaultError.focusLeft => l10n.vaultFocusLeft,
      VaultError.interrupted => l10n.vaultInterrupted,
      VaultError.busy => l10n.vaultBusy,
      VaultError.windowClosed => l10n.vaultWindowClosed,
      VaultError.locked => l10n.vaultLocked(name),
      VaultError.wrongPassword ||
      VaultError.wrongCode ||
      VaultError.unsupported ||
      VaultError.readOnly ||
      VaultError.notFound ||
      VaultError.badRequest ||
      VaultError.unavailable ||
      VaultError.failed => l10n.vaultUnavailable(name),
    };

class _AccountRow extends StatelessWidget {
  const _AccountRow({
    required this.account,
    required this.isSelected,
    required this.isBusy,
    required this.onTap,
    this.onCopyCode,
    super.key,
  });

  final VaultAccount account;
  final bool isSelected;
  final bool isBusy;
  final VoidCallback onTap;

  /// Copies the account's one-time code, when it has one.
  final Future<void> Function()? onCopyCode;

  @override
  Widget build(BuildContext context) {
    final userName = account.userName.isEmpty
        ? context.l10n.vaultNoUserName
        : account.userName;
    return ListTile(
      selected: isSelected,
      selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
      leading: VaultAccountIcon(account),
      title: Text(userName, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        account.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: isBusy
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : onCopyCode == null
          ? null
          : VaultCopyCodeButton(onCopy: onCopyCode!),
      onTap: onTap,
    );
  }
}

/// The vault a list of several shows, and the way back to them.
class _VaultHeader extends StatelessWidget {
  const _VaultHeader({required this.profile, required this.onBack});

  final VaultProfile? profile;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(4, 4, 16, 0),
    child: Row(
      spacing: 4,
      children: [
        IconButton(
          tooltip: context.l10n.back,
          onPressed: onBack,
          icon: const ShellIcon(MdiIcons.arrowLeft),
        ),
        Expanded(
          child: Text(
            vaultName(profile),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
      ],
    ),
  );
}

/// A vault among several: its name, then its account when it has a single
/// one for the site, which choosing it fills, its number of accounts, or its
/// state.
class _VaultRow extends StatelessWidget {
  const _VaultRow({
    required this.profile,
    required this.vault,
    required this.accounts,
    required this.isSelected,
    required this.isBusy,
    required this.onTap,
  });

  final VaultProfile? profile;
  final Vault? vault;
  final AsyncValue<List<VaultAccount>>? accounts;
  final bool isSelected;
  final bool isBusy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final profile = this.profile;
    final status = vault?.status;
    final found = accounts?.value;
    final detail = switch (found) {
      _ when status != VaultStatus.ready || profile == null =>
        profile == null ? '' : vaultStateLabel(l10n, profile, status),
      null => '…',
      [] => l10n.vaultNoAccountShort,
      [final account] =>
        account.userName.isEmpty ? l10n.vaultNoUserName : account.userName,
      _ => l10n.vaultAccountCount(found.length),
    };
    return ListTile(
      selected: isSelected,
      selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
      leading: ShellIcon(
        profile == null ? MdiIcons.keyVariant : vaultKindIcon(profile.kind),
      ),
      title: Text(
        vaultName(profile),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: isBusy
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          // Its single account is filled, not opened.
          : switch (found) {
              _ when status == VaultStatus.locked => const ShellIcon(
                MdiIcons.lockOutline,
              ),
              [_] => null,
              _ => const ShellIcon(MdiIcons.chevronRight),
            },
      onTap: onTap,
    );
  }
}
