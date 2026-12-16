import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/widget/card_header.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/expandable_row.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_keepass_file_chooser.dart';
import 'package:shell/vault/widget/vault_sign_in_form.dart';
import 'package:shell/vault/widget/vault_unlock_field.dart';

part 'vault_entries.dart';

/// The Passwords card.
Widget vaultSection(WidgetRef ref) => const VaultControl();

/// The vaults the user added, one row each, opened to manage it. Its header's
/// button opens the header, alone, on adding one: a Bitwarden account signed
/// in to there, or a KeePass file opened or made there.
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

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExpandableRow(
            builder: (context, {required isExpanded}) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Header(isExpanded: isExpanded),
                // Flexible: a direct child of the opened card's column, so
                // the screen's bounds reach it.
                if (isExpanded) const _AddVault(),
              ],
            ),
          ),
          for (final profile in profiles)
            _ProfileRow(profile.id, key: ValueKey(profile.id)),
          if (profiles.isNotEmpty) const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.isExpanded});

  final bool isExpanded;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return HelmCardHeader(
      icon: ShellIcon(isExpanded ? MdiIcons.plus : MdiIcons.keyVariant),
      title: isExpanded ? l10n.vaultAdd : l10n.passwords,
      trailing: isExpanded
          ? null
          : IconButton.filledTonal(
              tooltip: l10n.vaultAdd,
              visualDensity: VisualDensity.compact,
              onPressed: () => ExpandableContainer.of(context).expand(),
              icon: const ShellIcon(MdiIcons.plus),
              iconSize: 20,
              style: IconButton.styleFrom(padding: const EdgeInsets.all(4)),
            ),
    );
  }
}

/// A row's padding: its trailing button under the card header's, 16 from the
/// edge (a Material 3 list tile leaves 24).
const _rowPadding = EdgeInsetsDirectional.symmetric(horizontal: 16);

/// Where adding a vault stands.
enum _Step { kind, bitwarden, keePass, newKeePass }

/// Adds a vault, step by step: its kind, then a Bitwarden account's sign-in,
/// or a KeePass file opened or made. Nothing is added when the user gives
/// up; once added, the card closes on it.
class _AddVault extends HookConsumerWidget {
  const _AddVault();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final step = useState(_Step.kind);
    final profiles = ref.read(vaultProfilesProvider.notifier);
    final beingAdded = ref.read(vaultBeingAddedProvider.notifier);
    // The Bitwarden account signed in to: its profile is there first, its
    // provider keeping what signing in leaves.
    final account = useRef<String?>(null);

    // Given up (gone back, or the card closed): forgotten.
    void dropAccount() {
      if (account.value case final id?) {
        account.value = null;
        profiles.remove(id);
        beingAdded.id = null;
      }
    }

    final dropOnClose = useRef(dropAccount)..value = dropAccount;
    useEffect(
      () => () {
        // Not while the tree is being torn down.
        final drop = dropOnClose.value;
        unawaited(Future.microtask(drop));
      },
      const [],
    );

    void close() => ExpandableContainer.of(context).collapse();

    Future<void> openKeePass() async {
      final known = {
        for (final profile in ref.read(vaultProfilesProvider))
          ?profile.database,
      };
      final suggested = await keePassXcLastDatabase(
        ref.read(vaultHomeProvider),
      );
      if (!context.mounted) {
        return;
      }
      final database = await showKeePassFileChooser(
        context,
        title: l10n.vaultChooseDatabase,
        current: known.contains(suggested) ? null : suggested,
        databases: true,
      );
      if (database != null && context.mounted) {
        profiles.add('keepass', database: database);
        close();
      }
    }

    final children = switch (step.value) {
      _Step.kind => [
        ListTile(
          leading: const ShellIcon(MdiIcons.shieldKeyOutline),
          contentPadding: _rowPadding,
          title: Text(l10n.vaultAddBitwarden),
          trailing: const ShellIcon(MdiIcons.chevronRight),
          onTap: () {
            final profile = profiles.add('bitwarden');
            beingAdded.id = profile.id;
            account.value = profile.id;
            step.value = _Step.bitwarden;
          },
        ),
        ListTile(
          leading: const ShellIcon(MdiIcons.fileKeyOutline),
          contentPadding: _rowPadding,
          title: Text(l10n.vaultAddKeePass),
          trailing: const ShellIcon(MdiIcons.chevronRight),
          onTap: () => step.value = _Step.keePass,
        ),
      ],
      _Step.bitwarden => [
        if (account.value case final id?)
          VaultSignInForm(
            key: ValueKey(id),
            provider: id,
            onDone: () {
              account.value = null;
              beingAdded.id = null;
              close();
            },
            onBack: () {
              dropAccount();
              step.value = _Step.kind;
            },
          ),
      ],
      _Step.keePass => [
        ListTile(
          leading: const ShellIcon(MdiIcons.folderOpenOutline),
          contentPadding: _rowPadding,
          title: Text(l10n.vaultOpenFile),
          onTap: () => unawaited(openKeePass()),
        ),
        ListTile(
          leading: const ShellIcon(MdiIcons.filePlusOutline),
          contentPadding: _rowPadding,
          title: Text(l10n.vaultCreateFile),
          trailing: const ShellIcon(MdiIcons.chevronRight),
          onTap: () => step.value = _Step.newKeePass,
        ),
        _BackRow(onBack: () => step.value = _Step.kind),
      ],
      _Step.newKeePass => [
        _NewKeePassForm(
          onDone: close,
          onBack: () => step.value = _Step.keePass,
        ),
      ],
    };
    // A shade lighter than the opened card; a Material, so the rows' ink
    // paints on it.
    return Flexible(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: ListView(shrinkWrap: true, children: children),
      ),
    );
  }
}

/// Goes back a step.
class _BackRow extends StatelessWidget {
  const _BackRow({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
    child: Align(
      alignment: AlignmentDirectional.centerEnd,
      child: TextButton(onPressed: onBack, child: Text(context.l10n.back)),
    ),
  );
}

/// Makes a new KeePass database: where, and its master password, typed
/// twice. The provider writes it, never over a file, and opens it.
class _NewKeePassForm extends HookConsumerWidget {
  const _NewKeePassForm({required this.onDone, required this.onBack});

  final VoidCallback onDone;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final home = ref.watch(vaultHomeProvider);
    final path = useState<String?>(
      useMemoized(() => _newDatabasePath(home, l10n.passwords)),
    );
    final password = useTextEditingController();
    final confirmation = useTextEditingController();
    final passwordFocus = useFocusNode();
    final isObscured = useState(true);
    final isBusy = useState(false);
    final error = useState<String?>(null);
    useListenable(Listenable.merge([password, confirmation]));

    final differ =
        confirmation.text.isNotEmpty && confirmation.text != password.text;
    // As the fields are now: Enter may come before they are built again.
    bool canCreate() =>
        path.value != null &&
        password.text.isNotEmpty &&
        confirmation.text == password.text;

    Future<void> choose() async {
      final chosen = await showKeePassFileChooser(
        context,
        title: l10n.vaultNewDatabase,
        current:
            path.value ?? _newDatabasePath(home, l10n.passwords, free: false),
        databases: true,
        save: true,
      );
      if (chosen != null) {
        path.value = p.extension(chosen).isEmpty ? '$chosen.kdbx' : chosen;
        error.value = null;
      }
    }

    Future<void> create() async {
      final database = path.value;
      if (!canCreate() || isBusy.value || database == null) {
        return;
      }
      isBusy.value = true;
      error.value = null;
      final profiles = ref.read(vaultProfilesProvider.notifier);
      final beingAdded = ref.read(vaultBeingAddedProvider.notifier);
      final profile = profiles.add('keepass', database: database);
      beingAdded.id = profile.id;
      try {
        await ref
            .read(vaultsProvider.notifier)
            .create(profile.id, password: password.text);
        beingAdded.id = null;
        if (context.mounted) {
          onDone();
        }
      } on PlatformException catch (failure) {
        profiles.remove(profile.id);
        beingAdded.id = null;
        if (context.mounted) {
          error.value = switch (VaultError.byCode(failure.code)) {
            VaultError.badRequest => l10n.vaultFileExists,
            _ => l10n.vaultCannotCreate,
          };
        }
      } finally {
        if (context.mounted) {
          isBusy.value = false;
        }
      }
    }

    InputDecoration decoration(String label, {String? errorText}) =>
        InputDecoration(
          isDense: true,
          border: const OutlineInputBorder(),
          labelText: label,
          errorText: errorText,
          errorMaxLines: 3,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          title: Text(l10n.vaultDatabase),
          subtitle: Text(
            path.value ?? l10n.vaultNoDatabase(vaultKindName('keepass')),
          ),
          trailing: TextButton(
            onPressed: isBusy.value ? null : choose,
            child: Text(l10n.vaultChoose),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              TextField(
                controller: password,
                focusNode: passwordFocus,
                autofocus: true,
                obscureText: isObscured.value,
                enableSuggestions: false,
                autocorrect: false,
                readOnly: isBusy.value,
                decoration: decoration(l10n.vaultMasterPassword).copyWith(
                  suffixIcon: IconButton(
                    tooltip: isObscured.value
                        ? l10n.showPassword
                        : l10n.hidePassword,
                    icon: ShellIcon(
                      isObscured.value ? MdiIcons.eye : MdiIcons.eyeOff,
                    ),
                    onPressed: () => isObscured.value = !isObscured.value,
                  ),
                ),
              ),
              TextField(
                controller: confirmation,
                obscureText: isObscured.value,
                enableSuggestions: false,
                autocorrect: false,
                readOnly: isBusy.value,
                onSubmitted: (_) => create(),
                decoration: decoration(
                  l10n.vaultConfirmPassword,
                  errorText: differ ? l10n.vaultPasswordsDiffer : error.value,
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: isBusy.value ? null : onBack,
                    child: Text(l10n.back),
                  ),
                  FilledButton(
                    onPressed: isBusy.value || !canCreate() ? null : create,
                    child: isBusy.value
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(l10n.vaultCreate),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Where a new database named [name] goes first: in [home]'s Documents
/// folder (or [home]), if [free], only where no file is yet.
String? _newDatabasePath(String? home, String name, {bool free = true}) {
  if (home == null) {
    return null;
  }
  final documents = p.join(home, 'Documents');
  final folder = Directory(documents).existsSync() ? documents : home;
  final path = p.join(folder, '$name.kdbx');
  return !free || !File(path).existsSync() ? path : null;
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
    return ExpandableRow(
      builder: (context, {required isExpanded}) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ProfileTile(id, isExpanded: isExpanded),
          if (isExpanded) _ProfileDetails(id),
        ],
      ),
    );
  }
}

/// The vault [id]'s name and state.
class _ProfileTile extends ConsumerWidget {
  const _ProfileTile(this.id, {required this.isExpanded});

  final String id;
  final bool isExpanded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final profile = ref.watch(vaultProfileProvider(id));
    if (profile == null) {
      return const SizedBox.shrink();
    }
    final vault = ref.watch(vaultsProvider)[id];
    return ListTile(
      // Its button under the card header's.
      contentPadding: _rowPadding,
      leading: ShellIcon(vaultKindIcon(profile.kind)),
      title: Text(
        vaultName(profile),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '${vaultKindName(profile.kind)} · '
        '${_state(l10n, profile, vault?.status)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: ExpandableContainer.of(context).toggle,
      trailing: IconButton.filledTonal(
        onPressed: ExpandableContainer.of(context).toggle,
        icon: ShellIcon(isExpanded ? MdiIcons.chevronUp : MdiIcons.chevronDown),
        style: IconButton.styleFrom(padding: EdgeInsets.zero),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

/// The icon of a vault of [kind].
IconData vaultKindIcon(String kind) => switch (kind) {
  'bitwarden' => MdiIcons.shieldKeyOutline,
  _ => MdiIcons.fileKeyOutline,
};

/// [status] in a word, beside the vault's name.
String _state(
  AppLocalizations l10n,
  VaultProfile profile,
  VaultStatus? status,
) => switch (status) {
  null => '…',
  VaultStatus.ready => l10n.vaultUnlocked,
  VaultStatus.locked => l10n.vaultLockedShort,
  VaultStatus.notSignedIn when profile.kind == 'keepass' =>
    l10n.vaultFileMissing,
  VaultStatus.notSignedIn => l10n.vaultSignedOut,
  VaultStatus.unavailable ||
  VaultStatus.notInstalled ||
  VaultStatus.notRunning => l10n.vaultNotAnswering,
};

/// An opened vault: its entries, searched, each on a page of its own,
/// written there; its settings on a page too (locking it, its account or its
/// files, removing it). A vault not open asks for what opens it.
class _ProfileDetails extends HookConsumerWidget {
  const _ProfileDetails(this.id);

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final profile = ref.watch(vaultProfileProvider(id));
    final vault = ref.watch(vaultsProvider)[id];
    final vaults = ref.read(vaultsProvider.notifier);
    final profiles = ref.read(vaultProfilesProvider.notifier);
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

    Future<void> remove() => run(() async {
      // A Bitwarden account's vault is kept here: forgotten with it.
      if (profile.kind == 'bitwarden' &&
          vault?.status != VaultStatus.notSignedIn) {
        await vaults.signOut(profile.id);
      }
      profiles.remove(profile.id);
    });

    Future<void> chooseFile({required bool database}) async {
      final path = await showKeePassFileChooser(
        context,
        title: database ? l10n.vaultChooseDatabase : l10n.vaultChooseKeyFile,
        current: database
            ? profile.database
            : profile.keyFile ?? profile.database,
        databases: database,
      );
      if (path != null) {
        profiles.change(
          database
              ? profile.copyWith(database: path)
              : profile.copyWith(keyFile: path),
        );
      }
    }

    final status = vault?.status;
    final isReady = status == VaultStatus.ready;
    final canEdit = vault?.capabilities?.edit ?? false;
    void open(_Page to) => page.value = to;
    const entries = _EntriesPage();

    final settings = <Widget>[
      if (isReady)
        ListTile(
          leading: const ShellIcon(MdiIcons.lockOutline),
          title: Text(l10n.lock),
          enabled: !isBusy.value,
          onTap: () => run(() => vaults.lock(profile.id)),
        ),
      if (profile.kind == 'bitwarden' && status != VaultStatus.notSignedIn)
        ListTile(
          leading: const ShellIcon(MdiIcons.accountOutline),
          title: Text(
            profile.email ?? vaultKindName(profile.kind),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: switch (profile.server) {
            final server? => Text(Uri.tryParse(server)?.host ?? server),
            null => null,
          },
          trailing: TextButton(
            onPressed: isBusy.value
                ? null
                : () => run(() => vaults.signOut(profile.id)),
            child: Text(l10n.vaultSignOut),
          ),
        ),
      if (profile.kind != 'bitwarden') ...[
        ListTile(
          title: Text(l10n.vaultDatabase),
          subtitle: Text(
            profile.database ?? l10n.vaultNoDatabase(vaultName(profile)),
          ),
          trailing: TextButton(
            onPressed: () => chooseFile(database: true),
            child: Text(l10n.vaultChoose),
          ),
        ),
        ListTile(
          title: Text(l10n.vaultKeyFile),
          subtitle: Text(profile.keyFile ?? l10n.vaultNoKeyFile),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (profile.keyFile != null)
                IconButton(
                  tooltip: l10n.vaultRemoveKeyFile,
                  icon: const ShellIcon(MdiIcons.close),
                  onPressed: () =>
                      profiles.change(profile.copyWith(keyFile: null)),
                ),
              TextButton(
                onPressed: () => chooseFile(database: false),
                child: Text(l10n.vaultChoose),
              ),
            ],
          ),
        ),
      ],
      ListTile(
        leading: const ShellIcon(MdiIcons.deleteOutline),
        title: Text(l10n.vaultRemove),
        enabled: !isBusy.value,
        onTap: remove,
      ),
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
        ListTile(
          leading: const ShellIcon(MdiIcons.cogOutline),
          title: Text(l10n.settings),
          trailing: const ShellIcon(MdiIcons.chevronRight),
          onTap: () => open(const _SettingsPage()),
        ),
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
    // than the opened card; a Material, so the rows' ink paints on it.
    return Flexible(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: ListView(shrinkWrap: true, children: children),
      ),
    );
  }
}
