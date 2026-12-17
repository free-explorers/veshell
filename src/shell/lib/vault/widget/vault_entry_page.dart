import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/form/form_actions.dart';
import 'package:shell/shared/widget/form/password_field.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_address_list.dart';
import 'package:shell/vault/widget/vault_copy_code_button.dart';
import 'package:shell/vault/widget/vault_password_generator.dart';

/// A row's padding: its trailing button under the card header's, 16 from the
/// edge (a Material 3 list tile leaves 24).
const vaultRowPadding = EdgeInsetsDirectional.symmetric(horizontal: 16);

/// A page's title, and the way back.
class VaultPageHeader extends StatelessWidget {
  const VaultPageHeader({
    required this.title,
    required this.onBack,
    this.subtitle,
    this.actions = const [],
    super.key,
  });

  final String title;

  /// What [title] belongs to: a vault's account or file.
  final String? subtitle;
  final VoidCallback onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(4, 4, 8, 0),
    child: Row(
      children: [
        IconButton(
          tooltip: context.l10n.back,
          onPressed: onBack,
          icon: const ShellIcon(MdiIcons.arrowLeft),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (subtitle case final subtitle?)
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
            ],
          ),
        ),
        ...actions,
      ],
    ),
  );
}

/// What a page says in place of its rows.
class VaultMessage extends StatelessWidget {
  const VaultMessage(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// How long a button says what copying did.
const _copiedFor = Duration(seconds: 3);

/// Puts an entry's [field] on the clipboard, through the compositor: the
/// shell never sees it.
class _CopyButton extends HookWidget {
  const _CopyButton({
    required this.provider,
    required this.account,
    required this.field,
  });

  final String provider;
  final String account;
  final VaultField field;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // Copied (true), or not (false), a moment ago.
    final done = useState<bool?>(null);
    final timer = useRef<Timer?>(null);
    useEffect(
      () =>
          () => timer.value?.cancel(),
      const [],
    );

    Future<void> copy() async {
      bool copied;
      try {
        await VaultRequests.copy(provider, account, field);
        copied = true;
      } on PlatformException {
        copied = false;
      }
      if (!context.mounted) {
        return;
      }
      done.value = copied;
      timer.value?.cancel();
      timer.value = Timer(_copiedFor, () {
        if (context.mounted) {
          done.value = null;
        }
      });
    }

    return IconButton(
      tooltip: switch (done.value) {
        true => l10n.vaultCopied,
        false => l10n.vaultCannotRead,
        null =>
          field == VaultField.password
              ? l10n.vaultCopyPassword
              : l10n.vaultCopyUserName,
      },
      onPressed: copy,
      icon: ShellIcon(switch (done.value) {
        true => MdiIcons.check,
        false => MdiIcons.alertCircleOutline,
        null => MdiIcons.contentCopy,
      }),
    );
  }
}

/// The entry [account] of the vault [provider]: its fields, copied, its
/// password shown on demand; changed or deleted unless [readOnly].
class VaultEntryPage extends HookConsumerWidget {
  const VaultEntryPage({
    super.key,
    required this.provider,
    required this.account,
    required this.name,
    required this.readOnly,
    required this.onBack,
    required this.onEdit,
  });

  final String provider;
  final String account;

  /// The vault's name, in what it says.
  final String name;
  final bool readOnly;
  final VoidCallback onBack;
  final ValueChanged<VaultEntry> onEdit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final entry = ref.watch(vaultEntryProvider(provider, account));
    // The password the user asked to see, here only while the page is.
    final revealed = useState<String?>(null);
    final error = useState<String?>(null);
    final isConfirming = useState(false);
    final isBusy = useState(false);
    final value = entry.value;

    String message(PlatformException failure) =>
        switch (VaultError.byCode(failure.code)) {
          VaultError.protected => l10n.vaultProtected(name),
          VaultError.readOnly => l10n.vaultEntryReadOnly,
          _ => l10n.vaultCannotRead,
        };

    Future<void> reveal() async {
      if (revealed.value != null) {
        revealed.value = null;
        return;
      }
      try {
        final password = await VaultRequests.reveal(
          provider,
          account,
          VaultField.password,
        );
        if (context.mounted) {
          revealed.value = password;
          error.value = null;
        }
      } on PlatformException catch (failure) {
        if (context.mounted) {
          error.value = message(failure);
        }
      }
    }

    Future<void> delete() async {
      isBusy.value = true;
      try {
        await deleteVaultEntry(ref, provider, account);
        if (context.mounted) {
          onBack();
        }
      } on PlatformException catch (failure) {
        if (context.mounted) {
          error.value = message(failure);
          isConfirming.value = false;
        }
      } finally {
        if (context.mounted) {
          isBusy.value = false;
        }
      }
    }

    final canEdit = !readOnly && value != null && !isBusy.value;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        VaultPageHeader(
          title: value?.title ?? '',
          onBack: onBack,
          actions: [
            if (!readOnly) ...[
              IconButton(
                tooltip: l10n.vaultEdit,
                onPressed: canEdit ? () => onEdit(value) : null,
                icon: const ShellIcon(MdiIcons.pencilOutline),
              ),
              IconButton(
                tooltip: l10n.delete,
                onPressed: canEdit ? () => isConfirming.value = true : null,
                icon: const ShellIcon(MdiIcons.deleteOutline),
              ),
            ],
          ],
        ),
        if (entry.hasError)
          VaultMessage(l10n.vaultCannotRead)
        else if (value == null)
          const LinearProgressIndicator(minHeight: 2)
        else ...[
          ListTile(
            contentPadding: vaultRowPadding,
            leading: const ShellIcon(MdiIcons.accountOutline),
            title: Text(
              value.userName.isEmpty ? l10n.vaultNoUserName : value.userName,
            ),
            trailing: value.userName.isEmpty
                ? null
                : _CopyButton(
                    provider: provider,
                    account: account,
                    field: VaultField.userName,
                  ),
          ),
          ListTile(
            contentPadding: vaultRowPadding,
            leading: const ShellIcon(MdiIcons.keyOutline),
            title: Text(
              !value.hasPassword
                  ? l10n.vaultNoPassword
                  : revealed.value ?? '••••••••••••',
              style: revealed.value == null
                  ? null
                  : const TextStyle(fontFamily: 'monospace'),
            ),
            trailing: !value.hasPassword
                ? null
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: revealed.value == null
                            ? l10n.showPassword
                            : l10n.hidePassword,
                        onPressed: reveal,
                        icon: ShellIcon(
                          revealed.value == null
                              ? MdiIcons.eye
                              : MdiIcons.eyeOff,
                        ),
                      ),
                      _CopyButton(
                        provider: provider,
                        account: account,
                        field: VaultField.password,
                      ),
                    ],
                  ),
          ),
          if (value.hasTotp)
            ListTile(
              contentPadding: vaultRowPadding,
              leading: const ShellIcon(MdiIcons.twoFactorAuthentication),
              title: Text(l10n.vaultOneTimeCode),
              trailing: VaultCopyCodeButton(
                onCopy: () =>
                    VaultRequests.copy(provider, account, VaultField.totp),
              ),
            ),
          for (final url in value.urls)
            VaultAddressTile(address: url, contentPadding: vaultRowPadding),
          if (value.notes.isNotEmpty)
            ListTile(
              contentPadding: vaultRowPadding,
              leading: const ShellIcon(MdiIcons.noteTextOutline),
              title: Text(value.notes),
            ),
          if (error.value case final error?)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                error,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          if (isConfirming.value)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                spacing: 8,
                children: [
                  Expanded(child: Text(l10n.vaultDeleteEntry)),
                  TextButton(
                    onPressed: isBusy.value
                        ? null
                        : () => isConfirming.value = false,
                    child: Text(l10n.cancel),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.error,
                      foregroundColor: theme.colorScheme.onError,
                    ),
                    onPressed: isBusy.value ? null : delete,
                    child: Text(l10n.delete),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

/// Writes an entry of the vault [provider]: [entry], or a new one.
class VaultEntryForm extends HookConsumerWidget {
  const VaultEntryForm({
    super.key,
    required this.provider,
    required this.entry,
    required this.onBack,
    required this.onSaved,
  });

  final String provider;
  final VaultEntry? entry;
  final VoidCallback onBack;
  final ValueChanged<VaultEntry> onSaved;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final entry = this.entry;
    final title = useTextEditingController(text: entry?.title);
    final userName = useTextEditingController(text: entry?.userName);
    final password = useTextEditingController();
    final urls = useState(entry?.urls ?? const <String>[]);
    final notes = useTextEditingController(text: entry?.notes);
    final isObscured = useValueNotifier(true);
    final isBusy = useState(false);
    final error = useState<String?>(null);
    // How passwords are generated, shown once one was.
    final recipe = useState<PasswordRecipe?>(null);
    useListenable(title);

    void generate(PasswordRecipe next) {
      recipe.value = next;
      password.text = generatePassword(next);
      isObscured.value = false;
    }

    bool canSave() => title.text.trim().isNotEmpty && !isBusy.value;

    Future<void> save() async {
      if (!canSave()) {
        return;
      }
      isBusy.value = true;
      error.value = null;
      try {
        final saved = await saveVaultEntry(
          ref,
          provider,
          VaultEntryChange(
            id: entry?.id,
            title: title.text.trim(),
            userName: userName.text,
            // Left empty: kept as it is.
            password: password.text.isEmpty ? null : password.text,
            urls: urls.value,
            notes: notes.text,
          ),
        );
        if (context.mounted) {
          onSaved(saved);
        }
      } on PlatformException catch (failure) {
        if (context.mounted) {
          error.value = switch (VaultError.byCode(failure.code)) {
            VaultError.readOnly => l10n.vaultEntryReadOnly,
            _ => l10n.vaultCannotSave,
          };
        }
      } finally {
        if (context.mounted) {
          isBusy.value = false;
        }
      }
    }

    InputDecoration decoration(String label) =>
        InputDecoration(labelText: label);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        VaultPageHeader(
          title: entry == null ? l10n.vaultNewEntry : l10n.vaultEditEntry,
          onBack: onBack,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              TextField(
                controller: title,
                autofocus: true,
                readOnly: isBusy.value,
                decoration: decoration(l10n.vaultEntryTitle),
              ),
              TextField(
                controller: userName,
                readOnly: isBusy.value,
                autocorrect: false,
                enableSuggestions: false,
                decoration: decoration(l10n.vaultUserName),
              ),
              if (recipe.value case final current?)
                PasswordRecipeRow(
                  recipe: current,
                  onChanged: isBusy.value ? null : generate,
                ),
              PasswordField(
                controller: password,
                isObscured: isObscured,
                readOnly: isBusy.value,
                style: const TextStyle(fontFamily: 'monospace'),
                labelText: l10n.password,
                helperText: entry?.hasPassword ?? false
                    ? l10n.vaultPasswordUnchanged
                    : null,
                actions: [
                  IconButton(
                    tooltip: l10n.vaultGeneratePassword,
                    icon: const ShellIcon(MdiIcons.diceMultipleOutline),
                    onPressed: isBusy.value
                        ? null
                        : () =>
                              generate(recipe.value ?? const PasswordRecipe()),
                  ),
                ],
              ),
              VaultAddressEditor(
                addresses: urls.value,
                enabled: !isBusy.value,
                onChanged: (addresses) => urls.value = addresses,
              ),
              TextField(
                controller: notes,
                readOnly: isBusy.value,
                keyboardType: TextInputType.multiline,
                minLines: 2,
                maxLines: 6,
                decoration: decoration(
                  l10n.vaultNotes,
                ).copyWith(errorText: error.value, errorMaxLines: 3),
              ),
              FormActions(
                label: l10n.save,
                onPressed: canSave() ? save : null,
                isBusy: isBusy.value,
                secondary: [
                  TextButton(
                    onPressed: isBusy.value ? null : onBack,
                    child: Text(l10n.cancel),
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
