import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/widget/card_header.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/expandable_row.dart';
import 'package:shell/shared/widget/form/form_actions.dart';
import 'package:shell/shared/widget/form/password_field.dart';
import 'package:shell/shared/widget/form/search_field.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/settings/vault_profiles_editor.dart';
import 'package:shell/vault/widget/vault_account_icon.dart';
import 'package:shell/vault/widget/vault_address_list.dart';
import 'package:shell/vault/widget/vault_copy_code_button.dart';
import 'package:shell/vault/widget/vault_copy_menu.dart';
import 'package:shell/vault/widget/vault_password_generator.dart';
import 'package:shell/vault/widget/vault_sign_in_form.dart';
import 'package:shell/vault/widget/vault_unlock_field.dart';

part 'vault_entries.dart';

/// The Passwords card, once a vault is added (from the settings).
Widget? vaultSection(WidgetRef ref) {
  final beingAdded = ref.watch(vaultBeingAddedProvider);
  final hasVault = ref
      .watch(vaultProfilesProvider)
      .any((profile) => profile.id != beingAdded);
  return hasVault ? const VaultControl() : null;
}

/// The vaults the user added, one row each, opened to manage it. A single
/// vault is the card's only row; several are listed under its header.
class VaultControl extends HookConsumerWidget {
  const VaultControl({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final beingAdded = ref.watch(vaultBeingAddedProvider);
    final profiles = [
      for (final profile in ref.watch(vaultProfilesProvider))
        if (profile.id != beingAdded) profile,
    ];
    // What each vault is, once the card shows it.
    final ids = profiles.map((profile) => profile.id).join(',');
    useEffect(() {
      final vaults = ref.read(vaultsProvider.notifier);
      for (final profile in profiles) {
        if (ref.read(vaultsProvider)[profile.id] == null) {
          unawaited(
            vaults.refresh(profile.id).then<void>((_) {}, onError: (_) {}),
          );
        }
      }
      return null;
    }, [ids]);
    final isSingle = profiles.length == 1;
    if (isSingle) {
      return _SingleProfileCard(
        profiles.single.id,
        key: ValueKey(profiles.single.id),
      );
    }

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HelmCardHeader(
            icon: const ShellIcon(MdiIcons.keyVariant),
            title: context.l10n.passwords,
          ),
          for (final profile in profiles)
            _ProfileRow(profile.id, key: ValueKey(profile.id)),
          if (profiles.isNotEmpty) const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// A row's padding: its trailing button under the card header's, 16 from the
/// edge (a Material 3 list tile leaves 24).
const _rowPadding = EdgeInsetsDirectional.symmetric(horizontal: 16);

/// The only vault: the card is its header, and opens itself on what manages
/// it, raised over the screen as a vault's row would be.
class _SingleProfileCard extends StatelessWidget {
  const _SingleProfileCard(this.id, {super.key});

  final String id;

  @override
  Widget build(BuildContext context) {
    // The opened card is a route over the screen: its screen given again.
    final screenId = CurrentScreenId.maybeOf(context);
    return ExpandableContainer(
      builder: (context, {required isExpanded}) {
        final card = Card(
          elevation: isExpanded ? 3 : null,
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ProfileTile(id, isHeader: true, isExpanded: isExpanded),
              if (isExpanded) _ProfileDetails(id),
            ],
          ),
        );
        return screenId == null
            ? card
            : CurrentScreenId(screenId: screenId, child: card);
      },
    );
  }
}

/// A vault: its name and state, opened on what manages it.
///
/// The opened row is built apart from the card: what it shows watches the
/// vault itself, by its [id].
class _ProfileRow extends StatelessWidget {
  const _ProfileRow(this.id, {super.key});

  final String id;

  @override
  Widget build(BuildContext context) {
    // The opened row is a route over the screen: its screen given again.
    final screenId = CurrentScreenId.maybeOf(context);
    return ExpandableRow(
      builder: (context, {required isExpanded}) {
        final row = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ProfileTile(id, isHeader: false, isExpanded: isExpanded),
            if (isExpanded) _ProfileDetails(id),
          ],
        );
        return screenId == null
            ? row
            : CurrentScreenId(screenId: screenId, child: row);
      },
    );
  }
}

/// The vault [id]'s manager, its account or file below, and a padlock while
/// it is locked: the card's header ([isHeader]), its icon in the accent
/// colour, or one of its rows.
class _ProfileTile extends ConsumerWidget {
  const _ProfileTile(
    this.id, {
    required this.isHeader,
    required this.isExpanded,
  });

  final String id;
  final bool isHeader;
  final bool isExpanded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final profile = ref.watch(vaultProfileProvider(id));
    if (profile == null) {
      return const SizedBox.shrink();
    }
    final status = ref.watch(vaultsProvider)[id]?.status;
    // Locked, closed: a padlock in place of the arrow.
    final isLocked = !isExpanded && status == VaultStatus.locked;
    final toggle = ExpandableContainer.of(context).toggle;
    // As the Devices card's header button.
    final button = IconButton.filledTonal(
      tooltip: isLocked ? vaultStateLabel(l10n, profile, status) : null,
      visualDensity: VisualDensity.compact,
      onPressed: toggle,
      icon: ShellIcon(
        isLocked
            ? MdiIcons.lock
            : isExpanded
            ? MdiIcons.chevronUp
            : MdiIcons.chevronDown,
        // The padlock fills its circle less than an arrow does.
        size: isLocked ? 16 : null,
      ),
      iconSize: 20,
      style: IconButton.styleFrom(padding: const EdgeInsets.all(4)),
    );
    final icon = ShellIcon(vaultKindIcon(profile.kind));
    final account = vaultAccountName(profile);
    if (isHeader) {
      return InkWell(
        onTap: toggle,
        child: HelmCardHeader(
          icon: icon,
          title: vaultKindName(profile.kind),
          subtitle: account == null
              ? null
              : Text(
                  account,
                  style: Theme.of(context).textTheme.labelSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: button,
        ),
      );
    }
    return ListTile(
      // Its button under the card header's.
      contentPadding: _rowPadding,
      leading: icon,
      title: Text(
        vaultKindName(profile.kind),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: account == null
          ? null
          : Text(account, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: toggle,
      trailing: button,
    );
  }
}

/// An opened vault: its entries, searched, each on a page of its own,
/// written there; locking it on a page too, with the way to its settings
/// (its account or its files, removing it). A vault not open asks for what
/// opens it.
class _ProfileDetails extends HookConsumerWidget {
  const _ProfileDetails(this.id);

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final profile = ref.watch(vaultProfileProvider(id));
    final vault = ref.watch(vaultsProvider)[id];
    final vaults = ref.read(vaultsProvider.notifier);
    final isBusy = useState(false);
    final page = useState<_Page>(const _EntriesPage());
    // Removed, while the row closes.
    if (profile == null) {
      return const SizedBox.shrink();
    }

    Future<void> run(Future<void> Function() action) async {
      if (isBusy.value) {
        return;
      }
      isBusy.value = true;
      try {
        await action();
      } on PlatformException {
        // Its state stays as it was, as the row says.
      } finally {
        if (context.mounted) {
          isBusy.value = false;
        }
      }
    }

    final status = vault?.status;
    final isReady = status == VaultStatus.ready;
    final canEdit = vault?.capabilities?.edit ?? false;
    void open(_Page to) => page.value = to;
    const entries = _EntriesPage();

    // The row closed first: it is opened over the screen.
    void manage() {
      final screenId = CurrentScreenId.of(context);
      ExpandableContainer.of(context).collapse();
      openVaultSettings(ref, screenId, l10n.vaultProfiles);
    }

    final manageTile = ListTile(
      leading: const ShellIcon(MdiIcons.cogOutline),
      title: Text(l10n.vaultManage),
      trailing: const ShellIcon(MdiIcons.chevronRight),
      onTap: manage,
    );
    final settings = <Widget>[
      if (isReady)
        ListTile(
          leading: const ShellIcon(MdiIcons.lockOutline),
          title: Text(l10n.lock),
          enabled: !isBusy.value,
          onTap: () => run(() => vaults.lock(profile.id)),
        ),
      manageTile,
    ];

    final children = switch (page.value) {
      _SettingsPage() => [
        _PageHeader(title: l10n.settings, onBack: () => open(entries)),
        ...settings,
      ],
      // Not open: what opens it, its settings apart.
      _ when !isReady => [
        if (status == VaultStatus.locked)
          VaultUnlockField(
            key: ValueKey(profile.id),
            provider: profile.id,
            unlock: vault?.capabilities?.unlock ?? VaultUnlock.password,
            autofocus: true,
          ),
        if (profile.kind == 'bitwarden' && status == VaultStatus.notSignedIn)
          VaultSignInForm(key: ValueKey(profile.id), provider: profile.id),
        manageTile,
      ],
      // Its entries are not listed here: its settings alone.
      _ when !canEdit => settings,
      _EntriesPage() => [
        _Entries(
          provider: profile.id,
          canEdit: canEdit,
          onOpen: (account, {required readOnly}) =>
              open(_EntryPage(account, readOnly: readOnly)),
          onNew: () => open(const _EditPage(null)),
          onSettings: () => open(const _SettingsPage()),
        ),
      ],
      _EntryPage(:final account, :final readOnly) => [
        _Entry(
          key: ValueKey(account),
          provider: profile.id,
          account: account,
          name: vaultName(profile),
          readOnly: readOnly,
          onBack: () => open(entries),
          onEdit: (entry) => open(_EditPage(entry)),
        ),
      ],
      _EditPage(:final entry) => [
        _EntryForm(
          key: ValueKey(entry?.id),
          provider: profile.id,
          entry: entry,
          onBack: () => open(
            entry == null ? entries : _EntryPage(entry.id, readOnly: false),
          ),
          onSaved: (saved) => open(_EntryPage(saved.id, readOnly: false)),
        ),
      ],
    };
    // Flexible: a direct child of the opened row's column. A shade lighter
    // than the opened card; a Material, so the rows' ink paints on it. The
    // entries scroll on their own, under their search: not in a list.
    return Flexible(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: switch (children) {
          [final _Entries entries] => entries,
          _ => ListView(shrinkWrap: true, children: children),
        },
      ),
    );
  }
}
