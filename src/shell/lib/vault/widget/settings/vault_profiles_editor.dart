import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/model/search_mode.dart';
import 'package:shell/overview/provider/overview_search_text.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/overview/widget/search/settings/setting_value_editor.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/settings/provider/settings_editor_activation.dart';
import 'package:shell/shared/widget/form/form_actions.dart';
import 'package:shell/shared/widget/form/password_field.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_keepass_file_chooser.dart';
import 'package:shell/vault/widget/vault_sign_in_form.dart';

/// Shows the settings of the screen [screenId] on the vaults the user added:
/// searched by the setting's [name], its editor opened.
void openVaultSettings(WidgetRef ref, ScreenId screenId, String name) {
  ref
      .read(overviewStateProvider(screenId).notifier)
      .setSearchMode(SearchMode.settings);
  ref.read(overviewSearchTextProvider(screenId).notifier).setText(name);
  // Once the setting is listed: it opens on its request.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    ref
        .read(settingsEditorActivationProvider(screenId).notifier)
        .request(vaultProfilesPath);
  });
}

/// Trailing summary of the `passwordManagers.profiles` property: the vaults'
/// names.
class VaultProfilesValue extends ConsumerWidget {
  const VaultProfilesValue({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(vaultProfilesProvider);
    return Text(
      profiles.isEmpty ? context.l10n.none : profiles.map(vaultName).join(', '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// A page of the editor: the vaults, one of them, or one being added.
sealed class _Page {
  const _Page();
}

class _ListPage extends _Page {
  const _ListPage();
}

class _AddPage extends _Page {
  const _AddPage();
}

class _ProfilePage extends _Page {
  const _ProfilePage(this.id);

  final String id;
}

/// The vaults the user added, each opened on its settings (its account or
/// its files, removing it), and adding one: a Bitwarden account signed in
/// to there, or a KeePass file opened or made there.
class VaultProfilesEditor extends HookConsumerWidget
    implements SettingPropertyValueEditor<List<dynamic>> {
  const VaultProfilesEditor({
    required this.path,
    required this.property,
    super.key,
  });

  @override
  final String path;

  @override
  final SettingProperty<List<dynamic>> property;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final beingAdded = ref.watch(vaultBeingAddedProvider);
    final profiles = [
      for (final profile in ref.watch(vaultProfilesProvider))
        if (profile.id != beingAdded) profile,
    ];
    final page = useState<_Page>(const _ListPage());
    // What each vault is, once listed.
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
    void back() => page.value = const _ListPage();

    return switch (page.value) {
      _AddPage() => _AddVault(onDone: back),
      _ProfilePage(:final id) when profiles.any((p) => p.id == id) =>
        _ProfileSettings(id, key: ValueKey(id), onBack: back),
      _ => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final profile in profiles)
            _ProfileTile(
              profile.id,
              key: ValueKey(profile.id),
              onTap: () => page.value = _ProfilePage(profile.id),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.tonalIcon(
                onPressed: () => page.value = const _AddPage(),
                icon: const ShellIcon(MdiIcons.plus),
                label: Text(l10n.vaultAdd),
              ),
            ),
          ),
        ],
      ),
    };
  }
}

/// The vault [id]'s name, kind and state.
class _ProfileTile extends ConsumerWidget {
  const _ProfileTile(this.id, {required this.onTap, super.key});

  final String id;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(vaultProfileProvider(id));
    if (profile == null) {
      return const SizedBox.shrink();
    }
    final vault = ref.watch(vaultsProvider)[id];
    return ListTile(
      leading: ShellIcon(vaultKindIcon(profile.kind)),
      title: Text(
        vaultName(profile),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '${vaultKindName(profile.kind)} · '
        '${vaultStateLabel(context.l10n, profile, vault?.status)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: const ShellIcon(MdiIcons.chevronRight),
      onTap: onTap,
    );
  }
}

/// A page's title, with the way back.
class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.title, required this.onBack});

  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 4,
    children: [
      IconButton(
        tooltip: context.l10n.back,
        onPressed: onBack,
        icon: const ShellIcon(MdiIcons.arrowLeft),
      ),
      Expanded(
        child: Text(
          title,
          style: Theme.of(context).textTheme.titleMedium,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  );
}

/// The settings of the vault [id]: its Bitwarden account, signed in to or
/// out of, or its KeePass file's database and key file; removing it.
class _ProfileSettings extends HookConsumerWidget {
  const _ProfileSettings(this.id, {required this.onBack, super.key});

  final String id;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final profile = ref.watch(vaultProfileProvider(id));
    final vault = ref.watch(vaultsProvider)[id];
    final vaults = ref.read(vaultsProvider.notifier);
    final profiles = ref.read(vaultProfilesProvider.notifier);
    final isBusy = useState(false);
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
        // Its state stays as it was, as the page says.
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
      onBack();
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PageHeader(title: vaultName(profile), onBack: onBack),
        if (profile.kind == 'bitwarden')
          if (status == VaultStatus.notSignedIn)
            VaultSignInForm(key: ValueKey(profile.id), provider: profile.id)
          else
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
            )
        else ...[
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
      ],
    );
  }
}

/// Where adding a vault stands.
enum _Step { kind, bitwarden, keePass, newKeePass }

/// Adds a vault, step by step: its kind, then a Bitwarden account's sign-in,
/// or a KeePass file opened or made. Nothing is added when the user gives
/// up; once added, [onDone] goes back to the vaults.
class _AddVault extends HookConsumerWidget {
  const _AddVault({required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final step = useState(_Step.kind);
    final profiles = ref.read(vaultProfilesProvider.notifier);
    final beingAdded = ref.read(vaultBeingAddedProvider.notifier);
    // The Bitwarden account signed in to: its profile is there first, its
    // provider keeping what signing in leaves.
    final account = useRef<String?>(null);

    // Given up (gone back, or the editor closed): forgotten.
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
        onDone();
      }
    }

    final (title, children) = switch (step.value) {
      _Step.kind => (
        l10n.vaultAdd,
        [
          ListTile(
            leading: ShellIcon(vaultKindIcon('bitwarden')),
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
            leading: ShellIcon(vaultKindIcon('keepass')),
            title: Text(l10n.vaultAddKeePass),
            trailing: const ShellIcon(MdiIcons.chevronRight),
            onTap: () => step.value = _Step.keePass,
          ),
        ],
      ),
      _Step.bitwarden => (
        l10n.vaultAddBitwarden,
        [
          if (account.value case final id?)
            VaultSignInForm(
              key: ValueKey(id),
              provider: id,
              onDone: () {
                account.value = null;
                beingAdded.id = null;
                onDone();
              },
              onBack: () {
                dropAccount();
                step.value = _Step.kind;
              },
            ),
        ],
      ),
      _Step.keePass => (
        l10n.vaultAddKeePass,
        [
          ListTile(
            leading: const ShellIcon(MdiIcons.folderOpenOutline),
            title: Text(l10n.vaultOpenFile),
            onTap: () => unawaited(openKeePass()),
          ),
          ListTile(
            leading: const ShellIcon(MdiIcons.filePlusOutline),
            title: Text(l10n.vaultCreateFile),
            trailing: const ShellIcon(MdiIcons.chevronRight),
            onTap: () => step.value = _Step.newKeePass,
          ),
        ],
      ),
      _Step.newKeePass => (
        l10n.vaultCreateFile,
        [
          _NewKeePassForm(
            onDone: onDone,
            onBack: () => step.value = _Step.keePass,
          ),
        ],
      ),
    };
    void back() => switch (step.value) {
      _Step.kind => onDone(),
      _Step.bitwarden => () {
        dropAccount();
        step.value = _Step.kind;
      }(),
      _Step.keePass => step.value = _Step.kind,
      _Step.newKeePass => step.value = _Step.keePass,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PageHeader(title: title, onBack: back),
        ...children,
      ],
    );
  }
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
    // The two fields show or hide together.
    final isObscured = useValueNotifier(true);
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
              PasswordField(
                controller: password,
                focusNode: passwordFocus,
                autofocus: true,
                isObscured: isObscured,
                readOnly: isBusy.value,
                labelText: l10n.vaultMasterPassword,
              ),
              PasswordField(
                controller: confirmation,
                isObscured: isObscured,
                readOnly: isBusy.value,
                onSubmitted: (_) => create(),
                labelText: l10n.vaultConfirmPassword,
                errorText: differ ? l10n.vaultPasswordsDiffer : error.value,
              ),
              FormActions(
                label: l10n.vaultCreate,
                onPressed: canCreate() ? create : null,
                isBusy: isBusy.value,
                secondary: [
                  TextButton(
                    onPressed: isBusy.value ? null : onBack,
                    child: Text(l10n.back),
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
