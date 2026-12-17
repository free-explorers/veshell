part of 'vault_control.dart';

/// What an opened vault's row shows.
sealed class _Page {
  const _Page();
}

/// The vault's entries, searched.
final class _EntriesPage extends _Page {
  const _EntriesPage();
}

/// An entry, [readOnly] in a vault written by its own application only.
final class _EntryPage extends _Page {
  const _EntryPage(this.account, {required this.readOnly});

  final String account;
  final bool readOnly;
}

/// An entry written: a new one without [entry].
final class _EditPage extends _Page {
  const _EditPage(this.entry);

  final VaultEntry? entry;
}

/// What manages the vault: locking it, its account or its files, removing
/// it.
final class _SettingsPage extends _Page {
  const _SettingsPage();
}

/// A page's title, and the way back.
class _PageHeader extends StatelessWidget {
  const _PageHeader({
    required this.title,
    required this.onBack,
    this.actions = const [],
  });

  final String title;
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
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        ...actions,
      ],
    ),
  );
}

/// The entries of the vault [provider], searched; each opens on its page.
class _Entries extends HookConsumerWidget {
  const _Entries({
    required this.provider,
    required this.canEdit,
    required this.onOpen,
    required this.onNew,
    required this.onSettings,
  });

  final String provider;
  final bool canEdit;
  final void Function(String account, {required bool readOnly}) onOpen;
  final VoidCallback onNew;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final search = useTextEditingController();
    useListenable(search);
    final text = search.text.trim();
    final listing = ref.watch(vaultEntriesProvider(provider, text));
    // What was listed last, while the next search is on its way.
    final last = useRef<VaultListing?>(null);
    if (listing.value case final value?) {
      last.value = value;
    }
    final shown = last.value;
    final readOnly = shown?.readOnly ?? false;

    final background = theme.colorScheme.surfaceContainer;
    // As the Disks card's: one list, capped, its search pinned above the
    // rows rather than over them (the card has no room for it yet while it
    // opens). The opened vault's Flexible bounds it by the screen too.
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: _maxHeight),
      child: CustomScrollView(
        shrinkWrap: true,
        slivers: [
          PinnedHeaderSliver(
            child: Material(
              color: background,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 4),
                    child: Row(
                      spacing: 4,
                      children: [
                        Expanded(
                          child: SearchField(
                            controller: search,
                            autofocus: true,
                          ),
                        ),
                        if (canEdit && !readOnly)
                          IconButton(
                            tooltip: l10n.vaultNewEntry,
                            onPressed: onNew,
                            icon: const ShellIcon(MdiIcons.plus),
                          ),
                        IconButton(
                          tooltip: l10n.settings,
                          onPressed: onSettings,
                          icon: const ShellIcon(MdiIcons.cogOutline),
                        ),
                      ],
                    ),
                  ),
                  if (listing.isLoading)
                    const LinearProgressIndicator(minHeight: 2)
                  else
                    const SizedBox(height: 2),
                  if (readOnly)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: Text(
                        l10n.vaultReadOnly,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (listing.hasError && !listing.isLoading)
            SliverToBoxAdapter(child: _Message(l10n.vaultCannotRead))
          else if (shown != null && shown.accounts.isEmpty)
            SliverToBoxAdapter(child: _Message(l10n.vaultNoEntries))
          else if (shown != null)
            SliverList.list(
              children: [
                for (final account in shown.accounts)
                  ListTile(
                    key: ValueKey(account.id),
                    contentPadding: _rowPadding,
                    leading: VaultAccountIcon(account),
                    title: Text(
                      account.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: switch (_subtitle(account)) {
                      '' => null,
                      final subtitle => Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    },
                    onTap: () => onOpen(account.id, readOnly: readOnly),
                    // The row opens the entry's page; what it copies is in
                    // a menu.
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        VaultCopyMenu(provider: provider, account: account),
                        const ShellIcon(MdiIcons.chevronRight),
                      ],
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// An entry's user name and site, beside its title.
String _subtitle(VaultAccount account) {
  final host = Uri.tryParse(account.url)?.host ?? '';
  return [
    if (account.userName.isNotEmpty) account.userName,
    if (host.isNotEmpty) host else if (account.url.isNotEmpty) account.url,
  ].join(' · ');
}

class _Message extends StatelessWidget {
  const _Message(this.text);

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

/// The most an opened vault's entries take before they scroll.
const _maxHeight = 400.0;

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
class _Entry extends HookConsumerWidget {
  const _Entry({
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
        _PageHeader(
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
          _Message(l10n.vaultCannotRead)
        else if (value == null)
          const LinearProgressIndicator(minHeight: 2)
        else ...[
          ListTile(
            contentPadding: _rowPadding,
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
            contentPadding: _rowPadding,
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
              contentPadding: _rowPadding,
              leading: const ShellIcon(MdiIcons.twoFactorAuthentication),
              title: Text(l10n.vaultOneTimeCode),
              trailing: VaultCopyCodeButton(
                onCopy: () =>
                    VaultRequests.copy(provider, account, VaultField.totp),
              ),
            ),
          for (final url in value.urls)
            VaultAddressTile(address: url, contentPadding: _rowPadding),
          if (value.notes.isNotEmpty)
            ListTile(
              contentPadding: _rowPadding,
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
class _EntryForm extends HookConsumerWidget {
  const _EntryForm({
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
        _PageHeader(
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
