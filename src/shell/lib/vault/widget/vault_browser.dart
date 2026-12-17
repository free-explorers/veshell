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
import 'package:shell/shared/widget/form/search_field.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_account_icon.dart';
import 'package:shell/vault/widget/vault_copy_menu.dart';
import 'package:shell/vault/widget/vault_entry_page.dart';
import 'package:shell/vault/widget/vault_login_form.dart';
import 'package:shell/vault/widget/vault_sign_in_form.dart';
import 'package:shell/vault/widget/vault_unlock_field.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The login the vaults are opened for: tile [tile]'s page of [site], or,
/// with a [window], that meta window of an application, [site] being `app://`
/// and its desktop file's id (empty without one).
class VaultTarget {
  const VaultTarget({
    required this.tile,
    required this.site,
    this.window,
    this.siteName,
    this.onType,
  });

  final ApplicationTileId tile;
  final String site;

  /// The meta window the login is typed into, instead of the page.
  final String? window;

  /// What the user calls [site], when not its address: an application's name.
  final String? siteName;

  /// Gives [window] the keyboard back, for its login to be typed.
  final VoidCallback? onType;

  /// [site] as the user knows it.
  String get name => siteName ?? vaultSiteLabel(site);
}

/// [site] without its scheme, as the user knows it.
String vaultSiteLabel(String site) {
  final start = site.indexOf('://');
  return site.substring(math.max(0, start < 0 ? 0 : start + 3));
}

/// What the browser shows, the vaults themselves apart.
sealed class _Page {
  const _Page(this.provider);

  /// The vault the page is of.
  final String provider;
}

/// A vault: what opens it, then its entries, searched.
final class _VaultPage extends _Page {
  const _VaultPage(super.provider);
}

/// An entry, [readOnly] in a vault written by its own application only.
final class _EntryPage extends _Page {
  const _EntryPage(super.provider, this.account, {required this.readOnly});

  final String account;
  final bool readOnly;
}

/// An entry written: a new one without [entry].
final class _EditPage extends _Page {
  const _EditPage(super.provider, this.entry);

  final VaultEntry? entry;
}

/// A new login of the target's site, filled once saved.
final class _CreatePage extends _Page {
  const _CreatePage(super.provider);
}

/// The user's password managers, the same wherever they are opened: each
/// vault ([VaultProfileItem]), with its logins for the [target] below it once
/// it is open. A vault chosen is opened (its master password, or its sign-in)
/// then browsed: a login created first, the target's logins next,
/// highlighted, then the others, searched; each entry on a page of its own.
///
/// With a [target], choosing a login fills it in (the page's form, its code
/// field, or the window, typed into): its page is a button away. Without
/// one, choosing it opens its page.
///
/// The arrows select a row, Enter chooses it, Escape goes back, then closes
/// ([onClose], also called once a login filled the target). It starts on
/// [initialVault]'s page when given, and closes when that page does.
class VaultBrowser extends HookConsumerWidget {
  const VaultBrowser({
    this.target,
    this.initialVault,
    this.onClose,
    this.bodyColor,
    super.key,
  });

  final VaultTarget? target;
  final String? initialVault;
  final VoidCallback? onClose;

  /// What the page below its row is painted on, when it stands out from the
  /// row's (the Helm's opened row).
  final Color? bodyColor;

  /// How tall its lists get before they scroll.
  static const double maxListHeight = 400;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final target = this.target;
    final profiles = {
      for (final profile in ref.watch(vaultProfilesProvider))
        if (profile.id != ref.watch(vaultBeingAddedProvider))
          profile.id: profile,
    };
    final providers = profiles.keys.toList();
    final vaults = ref.watch(vaultsProvider);
    final pages = useState<List<_Page>>([
      if (initialVault case final vault?) _VaultPage(vault),
    ]);
    final page = pages.value.lastOrNull;
    final search = useTextEditingController();
    final searchFocus = useFocusNode();
    final panelFocus = useFocusNode();
    final text = useListenableSelector(search, () => search.text.trim());
    // The row the arrows selected; at first, the target's first login.
    final selected = useState<int?>(null);
    final filling = useState<(String, String)?>(null);
    final message = useState<String?>(null);
    // What a vault listed last, shown while the next search is on its way.
    final lastListing = useRef<(String, VaultListing)?>(null);
    // Enter pressed while the vault is searched: chosen once it answered.
    final isSubmitPending = useRef(false);
    // The page asks a one-time code: only the logins that have one fill it.
    final isCode = switch (target) {
      VaultTarget(window: null, :final tile) => ref.watch(
        browserLoginIsCodeProvider(tile),
      ),
      _ => false,
    };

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
    }, [providers.join(',')]);
    useEffect(() {
      selected.value = null;
      return null;
    }, [text, page]);

    // A vault removed, while it is shown.
    if (page != null && !profiles.containsKey(page.provider)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          pages.value = const [];
        }
      });
    }

    final pageVault = page == null ? null : vaults[page.provider];
    final isBrowsing =
        page is _VaultPage && pageVault?.status == VaultStatus.ready;
    // Asked for rather than `autofocus`, which leaves the keyboard to the page
    // that has it. A form takes it by itself.
    useEffect(() {
      if (page == null || page is _EntryPage) {
        panelFocus.requestFocus();
      } else if (isBrowsing) {
        searchFocus.requestFocus();
      }
      return null;
    }, [page, isBrowsing]);

    void open(_Page to) {
      isSubmitPending.value = false;
      message.value = null;
      search.clear();
      pages.value = [...pages.value, to];
    }

    void back() {
      isSubmitPending.value = false;
      message.value = null;
      if (page is _VaultPage) {
        search.clear();
      }
      // Opened on a vault (the Helm's), it closes with it, as Volume's rows
      // do.
      if (pages.value.isEmpty ||
          (initialVault != null && pages.value.length == 1)) {
        onClose?.call();
      } else {
        pages.value = pages.value.sublist(0, pages.value.length - 1);
      }
    }

    // Read when it is filled: the page may have changed since.
    Future<bool> isNotTargets(String provider, String account) async {
      if (target == null) {
        return false;
      }
      try {
        final accounts = await _targetAccounts(target, provider);
        return !accounts.any((other) => other.id == account);
      } on PlatformException {
        return false;
      }
    }

    Future<void> fill(
      String provider,
      VaultAccount account, {
      bool isNew = false,
      bool isTarget = false,
    }) async {
      if (target == null || filling.value != null) {
        return;
      }
      filling.value = (provider, account.id);
      message.value = null;
      // Not one of the target's: once it filled it, the user is offered to
      // add the site to the entry. A private page's site is not written
      // anywhere.
      final capabilities = vaults[provider]?.capabilities;
      final isPrivate = ref
          .read(browserAsksProvider.notifier)
          .isPrivate(target.tile.uuid);
      final isFound =
          !isNew &&
              !isTarget &&
              !isCode &&
              !isPrivate &&
              target.site.isNotEmpty &&
              (capabilities?.edit ?? false)
          ? isNotTargets(provider, account.id)
          : Future.value(false);
      // Said below the tab, after the list closed.
      final notices = ref.read(vaultNoticesProvider.notifier);
      try {
        if (target.window case final window?) {
          target.onType?.call();
          await VaultRequests.fillWindow(
            provider,
            window,
            account: account.id,
            app: target.site,
          );
        } else {
          await VaultRequests.fillPage(
            provider,
            target.tile,
            account: account.id,
            origin: target.site,
            isCode: isCode,
          );
        }
        if (await isFound) {
          notices.offerSite(target.tile, (
            provider: provider,
            account: account.id,
            title: account.title,
            site: target.site,
          ), siteName: target.siteName);
        }
        if (context.mounted) {
          filling.value = null;
          onClose?.call();
        }
      } on PlatformException catch (error) {
        if (context.mounted) {
          filling.value = null;
          message.value = _errorLabel(
            l10n,
            vaultName(profiles[provider]),
            VaultError.byCode(error.code),
          );
          // Created: the vault lists it, to fill it again.
          if (isNew && page is _CreatePage) {
            pages.value = pages.value.sublist(0, pages.value.length - 1);
          }
          // The window had the keyboard for its login; the form, for a new
          // one.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) {
              (isBrowsing ? searchFocus : panelFocus).requestFocus();
            }
          });
        }
      }
    }

    // The target's logins shown, the first of which is selected; else, with
    // a target or once something is searched, the first row is.
    final hasTargetLogins =
        target != null &&
        switch (page) {
          null => providers.any(
            (provider) =>
                vaults[provider]?.status == VaultStatus.ready &&
                (_targetLogins(
                      ref,
                      provider,
                      target,
                      '',
                      isCode: isCode,
                    ).value?.isNotEmpty ??
                    false),
          ),
          _VaultPage(:final provider) when isBrowsing =>
            _targetLogins(
                  ref,
                  provider,
                  target,
                  text,
                  isCode: isCode,
                ).value?.isNotEmpty ??
                false,
          _ => false,
        };
    final prefersFirst =
        !hasTargetLogins && (target != null || (isBrowsing && text.isNotEmpty));

    // What the arrows go through, in the order shown: each row's action.
    final choices = <VoidCallback>[];
    // The one selected, once its row is built.
    int? current;
    // Whether the next row added to [choices], one of the target's logins
    // or not ([isTarget]), is the one selected: the one the arrows chose,
    // else the first preferred.
    bool isSelected(VoidCallback choose, {bool isTarget = false}) {
      choices.add(choose);
      final index = choices.length - 1;
      final isIt = switch (selected.value) {
        final selected? => selected == index,
        null => (isTarget || prefersFirst) && current == null,
      };
      if (isIt) {
        current = index;
      }
      return isIt;
    }

    // Read when a key comes, which may be before the rows are built again.
    int? selectedNow() => selected.value ?? current;

    // The vault being searched, whose rows are those of the last search.
    final isSearching = switch (page) {
      _VaultPage(:final provider)
          when isBrowsing && (pageVault?.capabilities?.edit ?? false) =>
        ref.watch(vaultEntriesProvider(provider, text)).isLoading,
      _ => false,
    };

    void chooseSelected() {
      // The rows are not yet those of what is typed.
      if (isSearching || search.text.trim() != text) {
        isSubmitPending.value = true;
        return;
      }
      if (selectedNow() case final index? when index < choices.length) {
        choices[index]();
      }
    }

    Widget loginRow(
      String provider,
      VaultAccount account, {
      required bool readOnly,
      bool isTarget = false,
    }) {
      void openEntry() =>
          open(_EntryPage(provider, account.id, readOnly: readOnly));
      final choose = target == null
          ? openEntry
          : () => unawaited(fill(provider, account, isTarget: isTarget));
      return VaultLoginRow(
        key: ValueKey((provider, account.id)),
        provider: provider,
        account: account,
        isSelected: isSelected(choose, isTarget: isTarget),
        isTarget: isTarget,
        isBusy: filling.value == (provider, account.id),
        onTap: choose,
        onOpen: target == null ? null : openEntry,
      );
    }

    Widget createRow(String provider) {
      final choose = target == null
          ? () => open(_EditPage(provider, null))
          : () => open(_CreatePage(provider));
      return ListTile(
        key: ValueKey((provider, 'create')),
        contentPadding: vaultRowPadding,
        selected: isSelected(choose),
        selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
        leading: const ShellIcon(MdiIcons.accountPlus),
        title: Text(l10n.vaultCreateLogin),
        onTap: choose,
      );
    }

    // A login of the target's site can be created in [vault].
    bool canCreate(Vault? vault) =>
        !isCode &&
        (target == null || target.site.isNotEmpty) &&
        (vault?.capabilities?.edit ?? false);

    Widget list(List<Widget> slivers) => ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: maxListHeight),
      child: CustomScrollView(shrinkWrap: true, slivers: slivers),
    );

    final (Widget? header, Widget body) = switch (page) {
      null => (
        null,
        list([
          for (final provider in providers)
            ..._vaultSlivers(
              ref,
              context,
              provider: provider,
              profile: profiles[provider]!,
              vault: vaults[provider],
              target: target,
              isCode: isCode,
              isSelected: isSelected,
              onOpen: () => open(_VaultPage(provider)),
              loginRow: loginRow,
            ),
        ]),
      ),
      // Its row stays above it, closing it again.
      _VaultPage(:final provider) => (
        switch (profiles[provider]) {
          final profile? => VaultProfileItem(
            key: const ValueKey('vault-opened'),
            profile: profile,
            vault: vaults[provider],
            isOpened: true,
            onTap: back,
          ),
          null => null,
        },
        switch (vaults[provider]) {
          Vault(status: VaultStatus.ready) && final vault => list(
            _BrowseSlivers(
              ref,
              context,
              provider: provider,
              vault: vault,
              target: target,
              text: text,
              isCode: isCode,
              search: search,
              searchFocus: searchFocus,
              onSubmitted: chooseSelected,
              loginRow: loginRow,
              createRow: canCreate(vault) ? createRow : null,
              lastListing: lastListing,
            ).build(),
          ),
          Vault(status: VaultStatus.locked) && final vault => VaultUnlockField(
            key: ValueKey(provider),
            provider: provider,
            unlock: vault.capabilities?.unlock ?? VaultUnlock.password,
            autofocus: true,
          ),
          Vault(
            status: VaultStatus.notSignedIn,
            capabilities: VaultCapabilities(signIn: true),
          ) =>
            SingleChildScrollView(
              child: VaultSignInForm(
                key: ValueKey(provider),
                provider: provider,
              ),
            ),
          final Vault vault => VaultMessage(
            vaultStatusLabel(l10n, profiles[provider], vault.status),
          ),
          null => const LinearProgressIndicator(minHeight: 2),
        },
      ),
      _EntryPage(:final provider, :final account, :final readOnly) => (
        null,
        SingleChildScrollView(
          child: VaultEntryPage(
            key: ValueKey(account),
            provider: provider,
            account: account,
            name: vaultName(profiles[provider]),
            readOnly: readOnly,
            onBack: back,
            onEdit: (entry) => open(_EditPage(provider, entry)),
          ),
        ),
      ),
      _EditPage(:final provider, :final entry) => (
        null,
        SingleChildScrollView(
          child: VaultEntryForm(
            key: ValueKey(entry?.id),
            provider: provider,
            entry: entry,
            onBack: back,
            // The page shown in its place.
            onSaved: (saved) => pages.value = [
              ...pages.value.sublist(0, pages.value.length - 1),
              if (entry == null)
                _EntryPage(provider, saved.id, readOnly: false),
            ],
          ),
        ),
      ),
      _CreatePage(:final provider) when target != null => (
        VaultPageHeader(title: l10n.vaultCreateLogin, onBack: back),
        SingleChildScrollView(
          child: VaultLoginForm(
            key: ValueKey(provider),
            provider: provider,
            site: target.site,
            siteName: target.name,
            onCancel: back,
            onSaved: (entry) => unawaited(
              fill(
                provider,
                VaultAccount(
                  id: entry.id,
                  title: entry.title,
                  userName: entry.userName,
                ),
                isNew: true,
              ),
            ),
          ),
        ),
      ),
      _CreatePage() => (null, const SizedBox.shrink()),
    };

    void move(int by) {
      if (choices.isEmpty) {
        return;
      }
      selected.value = switch (selectedNow()) {
        final index? => (index + by) % choices.length,
        null => by > 0 ? 0 : choices.length - 1,
      };
    }

    // A form's own keys go to it.
    // Its rows are the search's now.
    if (isSubmitPending.value && !isSearching) {
      isSubmitPending.value = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          chooseSelected();
        }
      });
    }

    final isForm =
        page is _EditPage ||
        page is _CreatePage ||
        (page is _VaultPage && !isBrowsing);
    return Shortcuts(
      // Enter is the fields': see `BrowserAddressField`.
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.enter):
            DoNothingAndStopPropagationTextIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter):
            DoNothingAndStopPropagationTextIntent(),
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): back,
          if (!isForm) ...{
            const SingleActivator(LogicalKeyboardKey.arrowDown): () => move(1),
            const SingleActivator(LogicalKeyboardKey.arrowUp): () => move(-1),
          },
          // Without a field to say it, as the search does.
          if (page == null) ...{
            const SingleActivator(LogicalKeyboardKey.enter): chooseSelected,
            const SingleActivator(LogicalKeyboardKey.numpadEnter):
                chooseSelected,
          },
        },
        // Escape goes back without a field to type in, too.
        child: Focus(
          focusNode: panelFocus,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ?header,
              // Squeezed while the Helm's card rises: what is not a list
              // scrolls too.
              Flexible(
                child: _onColor(bodyColor, switch (body) {
                  ConstrainedBox() || SingleChildScrollView() => body,
                  _ => SingleChildScrollView(child: body),
                }),
              ),
              if (message.value case final message?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Text(
                    message,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A vault's row, then, open with a [target], its logins for it.
List<Widget> _vaultSlivers(
  WidgetRef ref,
  BuildContext context, {
  required String provider,
  required VaultProfile profile,
  required Vault? vault,
  required VaultTarget? target,
  required bool isCode,
  required bool Function(VoidCallback, {bool isTarget}) isSelected,
  required VoidCallback onOpen,
  required Widget Function(
    String provider,
    VaultAccount account, {
    required bool readOnly,
    bool isTarget,
  })
  loginRow,
}) {
  final item = SliverToBoxAdapter(
    child: VaultProfileItem(
      profile: profile,
      vault: vault,
      isSelected: isSelected(onOpen),
      onTap: onOpen,
    ),
  );
  if (target == null || vault?.status != VaultStatus.ready) {
    return [item];
  }
  final found = _targetLogins(ref, provider, target, '', isCode: isCode);
  final l10n = context.l10n;
  return [
    item,
    switch (found) {
      AsyncValue(isLoading: true) => const SliverToBoxAdapter(
        child: LinearProgressIndicator(minHeight: 2),
      ),
      AsyncValue(hasError: true) => SliverToBoxAdapter(
        child: VaultMessage(l10n.vaultCannotRead),
      ),
      // Nothing below it: browsing it creates one.
      AsyncValue(value: [] || null) => const SliverToBoxAdapter(),
      AsyncValue(value: final accounts?) => SliverList.list(
        children: [
          for (final account in accounts)
            loginRow(provider, account, readOnly: false, isTarget: true),
        ],
      ),
    },
  ];
}

/// An open vault, browsed: its search, which scrolls with it, a login
/// created first ([createRow]), the [target]'s logins next, then the
/// others.
class _BrowseSlivers {
  const _BrowseSlivers(
    this.ref,
    this.context, {
    required this.provider,
    required this.vault,
    required this.target,
    required this.text,
    required this.isCode,
    required this.search,
    required this.searchFocus,
    required this.onSubmitted,
    required this.loginRow,
    required this.createRow,
    required this.lastListing,
  });

  final WidgetRef ref;
  final BuildContext context;
  final String provider;
  final Vault vault;
  final VaultTarget? target;
  final String text;
  final bool isCode;
  final TextEditingController search;
  final FocusNode searchFocus;
  final VoidCallback onSubmitted;
  final Widget Function(
    String provider,
    VaultAccount account, {
    required bool readOnly,
    bool isTarget,
  })
  loginRow;
  final Widget Function(String provider)? createRow;

  /// What a vault listed last, with the vault's id.
  final ObjectRef<(String, VaultListing)?> lastListing;

  List<Widget> build() {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    // Only a vault that can be written lists its entries.
    final listing = (vault.capabilities?.edit ?? false)
        ? ref.watch(vaultEntriesProvider(provider, text))
        : const AsyncValue.data(VaultListing());
    if (listing.value case final value?) {
      lastListing.value = (provider, value);
    }
    final shown = switch (lastListing.value) {
      (final listed, final value) when listed == provider => value,
      _ => null,
    };
    final readOnly = shown?.readOnly ?? false;
    final target = this.target;
    final matches = target == null
        ? const <VaultAccount>[]
        : _targetLogins(ref, provider, target, text, isCode: isCode).value ??
              const <VaultAccount>[];
    final ids = {for (final account in matches) account.id};
    final others = [
      for (final account in shown?.accounts ?? const <VaultAccount>[])
        if (!ids.contains(account.id) && (!isCode || account.hasTotp)) account,
    ];
    final createRow = readOnly || text.isNotEmpty ? null : this.createRow;
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 4),
          child: Row(
            spacing: 4,
            children: [
              Expanded(
                child: SearchField(
                  key: const ValueKey('search'),
                  controller: search,
                  focusNode: searchFocus,
                  onEditingComplete: () {},
                  onSubmitted: (_) => onSubmitted(),
                ),
              ),
              _VaultMenu(provider: provider, vault: vault),
            ],
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: listing.isLoading
            ? const LinearProgressIndicator(minHeight: 2)
            : const SizedBox(height: 2),
      ),
      if (readOnly)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(
              l10n.vaultReadOnly,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      SliverList.list(
        children: [
          ?createRow?.call(provider),
          for (final account in matches)
            loginRow(provider, account, readOnly: readOnly, isTarget: true),
          if (listing.hasError && !listing.isLoading)
            VaultMessage(l10n.vaultCannotRead)
          else if (shown != null && matches.isEmpty && others.isEmpty)
            VaultMessage(
              text.isEmpty ? l10n.vaultNoEntries : l10n.vaultNoMatch,
            ),
          for (final account in others)
            loginRow(provider, account, readOnly: readOnly),
        ],
      ),
    ];
  }
}

/// What [provider] has for [target], matching [text]: only those with a
/// one-time code when the page asks one ([isCode]).
AsyncValue<List<VaultAccount>> _targetLogins(
  WidgetRef ref,
  String provider,
  VaultTarget target,
  String text, {
  required bool isCode,
}) {
  // An application without a desktop file is in no entry.
  if (target.window != null && target.site.isEmpty) {
    return const AsyncValue.data([]);
  }
  final accounts = ref.watch(switch (target.window) {
    null => vaultPageAccountsProvider(provider, target.tile),
    final window => vaultWindowAccountsProvider(provider, window, target.site),
  });
  final needle = text.toLowerCase();
  return accounts.whenData(
    (accounts) => [
      for (final account in accounts)
        if ((!isCode || account.hasTotp) &&
            (account.title.toLowerCase().contains(needle) ||
                account.userName.toLowerCase().contains(needle)))
          account,
    ],
  );
}

/// The accounts of the page, or of the window's application, as they are
/// now.
Future<List<VaultAccount>> _targetAccounts(
  VaultTarget target,
  String provider,
) => switch (target.window) {
  null => VaultRequests.pageAccounts(provider, target.tile, asked: false),
  _ when target.site.isEmpty => Future.value(const []),
  final window => VaultRequests.windowAccounts(
    provider,
    window,
    app: target.site,
    asked: false,
  ),
};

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

/// A vault: its manager, then its account or file, a padlock while it is
/// locked, else the way in.
class VaultProfileItem extends StatelessWidget {
  const VaultProfileItem({
    required this.profile,
    required this.vault,
    required this.onTap,
    this.isSelected = false,
    this.isOpened = false,
    super.key,
  });

  final VaultProfile profile;
  final Vault? vault;
  final VoidCallback onTap;
  final bool isSelected;

  /// Shown above the vault opened, which choosing it closes.
  final bool isOpened;

  @override
  Widget build(BuildContext context) {
    final status = vault?.status;
    final isLocked = !isOpened && status == VaultStatus.locked;
    final account = vaultAccountName(profile);
    return ListTile(
      key: ValueKey(('vault', profile.id)),
      contentPadding: vaultRowPadding,
      selected: isSelected,
      selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
      leading: ShellIcon(vaultKindIcon(profile.kind)),
      title: Text(
        vaultKindName(profile.kind),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: account == null
          ? null
          : Text(account, maxLines: 1, overflow: TextOverflow.ellipsis),
      // As the Helm's rows' buttons, its arrow pointing up once it is opened;
      // while it is locked, a padlock in the accent colour, without a circle.
      trailing: isLocked
          ? IconButton(
              tooltip: vaultStateLabel(context.l10n, profile, status),
              visualDensity: VisualDensity.compact,
              onPressed: onTap,
              color: Theme.of(context).colorScheme.primary,
              icon: const ShellIcon(MdiIcons.lock),
              style: IconButton.styleFrom(padding: EdgeInsets.zero),
            )
          : IconButton.filledTonal(
              tooltip: vaultStateLabel(context.l10n, profile, status),
              visualDensity: VisualDensity.compact,
              onPressed: onTap,
              icon: ShellIcon(
                isOpened ? MdiIcons.chevronUp : MdiIcons.chevronDown,
              ),
              // As the Volume card's.
              style: IconButton.styleFrom(padding: EdgeInsets.zero),
            ),
      onTap: onTap,
    );
  }
}

/// A login of the vault [provider]: its title, user name and site. Without
/// [onOpen], choosing it opens its page; with it, choosing it fills the
/// target, and [onOpen] opens its page. [isTarget]: one of the target's,
/// highlighted.
class VaultLoginRow extends StatelessWidget {
  const VaultLoginRow({
    required this.provider,
    required this.account,
    required this.onTap,
    this.onOpen,
    this.isSelected = false,
    this.isTarget = false,
    this.isBusy = false,
    super.key,
  });

  final String provider;
  final VaultAccount account;
  final VoidCallback onTap;
  final VoidCallback? onOpen;
  final bool isSelected;
  final bool isTarget;
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final onOpen = this.onOpen;
    return ListTile(
      contentPadding: vaultRowPadding,
      selected: isSelected,
      selectedTileColor: colors.secondaryContainer,
      tileColor: isTarget ? colors.surfaceContainerHighest : null,
      leading: VaultAccountIcon(account),
      title: Text(account.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: switch (vaultLoginSubtitle(account)) {
        '' => null,
        final subtitle => Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      },
      onTap: onTap,
      // What it copies is in a menu.
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          if (isBusy)
            const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            VaultCopyMenu(provider: provider, account: account),
          if (onOpen == null)
            const ShellIcon(MdiIcons.chevronRight)
          else
            IconButton(
              tooltip: context.l10n.vaultShowEntry,
              visualDensity: VisualDensity.compact,
              iconSize: 20,
              onPressed: onOpen,
              icon: const ShellIcon(MdiIcons.eye),
            ),
        ],
      ),
    );
  }
}

/// A login's user name and site, beside its title.
String vaultLoginSubtitle(VaultAccount account) {
  final host = Uri.tryParse(account.url)?.host ?? '';
  return [
    if (account.userName.isEmpty) '' else account.userName,
    if (host.isNotEmpty) host else if (account.url.isNotEmpty) account.url,
  ].where((part) => part.isNotEmpty).join(' · ');
}

/// What is done to the open vault [provider]: synchronizing it, when its
/// manager can, and locking it, which leads back to what opens it.
class _VaultMenu extends HookConsumerWidget {
  const _VaultMenu({required this.provider, required this.vault});

  final String provider;
  final Vault vault;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final isSyncing = useState(false);
    final canSync = vault.capabilities?.sync ?? false;
    final canLock = vault.capabilities?.lock ?? false;
    if (!canSync && !canLock) {
      return const SizedBox.shrink();
    }

    Future<void> sync() async {
      isSyncing.value = true;
      try {
        await syncVault(ref, provider);
      } on PlatformException {
        // Its state stays as it was, as the vault's row says.
      } finally {
        if (context.mounted) {
          isSyncing.value = false;
        }
      }
    }

    Future<void> lock() async {
      try {
        await ref.read(vaultsProvider.notifier).lock(provider);
      } on PlatformException {
        // Its state stays as it was, as the vault's row says.
      }
    }

    if (isSyncing.value) {
      return const IconButton(
        onPressed: null,
        icon: SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    return PopupMenuButton<VoidCallback>(
      key: const ValueKey('vault-menu'),
      tooltip: l10n.more,
      icon: const ShellIcon(MdiIcons.dotsVertical),
      onSelected: (action) => action(),
      itemBuilder: (context) => [
        if (canSync)
          PopupMenuItem(
            key: const ValueKey('vault-sync'),
            value: () => unawaited(sync()),
            child: ListTile(
              leading: const ShellIcon(MdiIcons.syncIcon),
              title: Text(l10n.vaultSync),
            ),
          ),
        if (canLock)
          PopupMenuItem(
            key: const ValueKey('vault-lock'),
            value: () => unawaited(lock()),
            child: ListTile(
              leading: const ShellIcon(MdiIcons.lock),
              title: Text(l10n.lock),
            ),
          ),
      ],
    );
  }
}

/// [child] on [color], a Material so that its rows' ink paints on it.
Widget _onColor(Color? color, Widget child) =>
    color == null ? child : Material(color: color, child: child);
