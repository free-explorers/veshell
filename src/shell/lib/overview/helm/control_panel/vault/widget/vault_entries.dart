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

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 4),
          child: Row(
            spacing: 4,
            children: [
              Expanded(
                child: TextField(
                  controller: search,
                  autofocus: true,
                  decoration: InputDecoration(
                    isDense: true,
                    border: const OutlineInputBorder(),
                    hintText: l10n.search,
                    prefixIcon: const ShellIcon(MdiIcons.magnify),
                    suffixIcon: text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: l10n.close,
                            icon: const ShellIcon(MdiIcons.close),
                            onPressed: search.clear,
                          ),
                  ),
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
        if (listing.hasError && !listing.isLoading)
          _Message(l10n.vaultCannotRead)
        else if (shown != null && shown.accounts.isEmpty)
          _Message(l10n.vaultNoEntries)
        else if (shown != null)
          for (final account in shown.accounts)
            ListTile(
              key: ValueKey(account.id),
              contentPadding: _rowPadding,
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
              trailing: _CopyButton(
                provider: provider,
                account: account.id,
                field: VaultField.password,
              ),
            ),
      ],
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
          for (final url in value.urls)
            ListTile(
              contentPadding: _rowPadding,
              leading: const ShellIcon(MdiIcons.web),
              title: Text(url, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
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
    final urls = useTextEditingController(text: entry?.urls.join('\n'));
    final notes = useTextEditingController(text: entry?.notes);
    final isObscured = useState(true);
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
            urls: [
              for (final url in urls.text.split('\n'))
                if (url.trim().isNotEmpty) url.trim(),
            ],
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

    InputDecoration decoration(String label) => InputDecoration(
      isDense: true,
      border: const OutlineInputBorder(),
      labelText: label,
    );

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
                _PasswordRecipeRow(
                  recipe: current,
                  onChanged: isBusy.value ? null : generate,
                ),
              TextField(
                controller: password,
                readOnly: isBusy.value,
                obscureText: isObscured.value,
                autocorrect: false,
                enableSuggestions: false,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: decoration(l10n.password).copyWith(
                  helperText: entry?.hasPassword ?? false
                      ? l10n.vaultPasswordUnchanged
                      : null,
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: l10n.vaultGeneratePassword,
                        icon: const ShellIcon(MdiIcons.diceMultipleOutline),
                        onPressed: isBusy.value
                            ? null
                            : () => generate(
                                recipe.value ?? const PasswordRecipe(),
                              ),
                      ),
                      IconButton(
                        tooltip: isObscured.value
                            ? l10n.showPassword
                            : l10n.hidePassword,
                        icon: ShellIcon(
                          isObscured.value ? MdiIcons.eye : MdiIcons.eyeOff,
                        ),
                        onPressed: () => isObscured.value = !isObscured.value,
                      ),
                    ],
                  ),
                ),
              ),
              TextField(
                controller: urls,
                readOnly: isBusy.value,
                autocorrect: false,
                keyboardType: TextInputType.multiline,
                minLines: 1,
                maxLines: 4,
                decoration: decoration(l10n.vaultAddresses),
              ),
              TextField(
                controller: notes,
                readOnly: isBusy.value,
                keyboardType: TextInputType.multiline,
                minLines: 2,
                maxLines: 6,
                decoration: decoration(l10n.vaultNotes)
                    .copyWith(errorText: error.value, errorMaxLines: 3),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: isBusy.value ? null : onBack,
                    child: Text(l10n.cancel),
                  ),
                  FilledButton(
                    onPressed: canSave() ? save : null,
                    child: isBusy.value
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(l10n.save),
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

/// How a password is generated: its length, and the kinds of characters
/// drawn, each among them.
@immutable
class PasswordRecipe {
  const PasswordRecipe({
    this.length = 20,
    this.lowerCase = true,
    this.upperCase = true,
    this.digits = true,
    this.symbols = true,
  });

  static const minLength = 8;
  static const maxLength = 64;

  final int length;
  final bool lowerCase;
  final bool upperCase;
  final bool digits;
  final bool symbols;

  /// The characters of each kind drawn; those that look alike (`l`, `I`,
  /// `O`, `0`, `1`) are left out.
  List<String> get kinds => [
    if (lowerCase) 'abcdefghijkmnopqrstuvwxyz',
    if (upperCase) 'ABCDEFGHJKLMNPQRSTUVWXYZ',
    if (digits) '23456789',
    if (symbols) '!#%&*+-=?@_',
  ];

  PasswordRecipe copyWith({
    int? length,
    bool? lowerCase,
    bool? upperCase,
    bool? digits,
    bool? symbols,
  }) => PasswordRecipe(
    length: length ?? this.length,
    lowerCase: lowerCase ?? this.lowerCase,
    upperCase: upperCase ?? this.upperCase,
    digits: digits ?? this.digits,
    symbols: symbols ?? this.symbols,
  );
}

/// A new password as [recipe] says, drawn by a secure random generator.
@visibleForTesting
String generatePassword([PasswordRecipe recipe = const PasswordRecipe()]) {
  final kinds = recipe.kinds;
  if (kinds.isEmpty) {
    throw ArgumentError('No kind of character to draw');
  }
  final all = kinds.join();
  final random = Random.secure();
  while (true) {
    final password = String.fromCharCodes([
      for (var i = 0; i < recipe.length; i++)
        all.codeUnitAt(random.nextInt(all.length)),
    ]);
    final hasEach = kinds.every(
      (characters) => password.split('').any(characters.contains),
    );
    if (hasEach) {
      return password;
    }
  }
}

/// How passwords are generated, above the password field once one was: its
/// length, and the kinds of characters, one at least. Each change generates
/// another.
class _PasswordRecipeRow extends StatelessWidget {
  const _PasswordRecipeRow({required this.recipe, required this.onChanged});

  final PasswordRecipe recipe;
  final ValueChanged<PasswordRecipe>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final onChanged = this.onChanged;
    final kinds = recipe.kinds.length;

    Widget kind(
      String label,
      String tooltip, {
      required bool selected,
      required PasswordRecipe Function(bool selected) change,
    }) => Tooltip(
      message: tooltip,
      child: FilterChip(
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        // The last kind stays.
        onSelected: onChanged == null || (selected && kinds == 1)
            ? null
            : (selected) => onChanged(change(selected)),
      ),
    );

    return Row(
      spacing: 4,
      children: [
        Tooltip(
          message: l10n.vaultPasswordLength,
          child: SizedBox(
            width: 24,
            child: Text(
              '${recipe.length}',
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ),
        ),
        Expanded(
          child: Slider(
            value: recipe.length.toDouble(),
            min: PasswordRecipe.minLength.toDouble(),
            max: PasswordRecipe.maxLength.toDouble(),
            divisions: PasswordRecipe.maxLength - PasswordRecipe.minLength,
            label: '${recipe.length}',
            semanticFormatterCallback: (value) =>
                '${l10n.vaultPasswordLength} ${value.round()}',
            onChanged: onChanged == null
                ? null
                : (value) {
                    if (value.round() != recipe.length) {
                      onChanged(recipe.copyWith(length: value.round()));
                    }
                  },
          ),
        ),
        kind(
          'A-Z',
          l10n.vaultUpperCase,
          selected: recipe.upperCase,
          change: (selected) => recipe.copyWith(upperCase: selected),
        ),
        kind(
          'a-z',
          l10n.vaultLowerCase,
          selected: recipe.lowerCase,
          change: (selected) => recipe.copyWith(lowerCase: selected),
        ),
        kind(
          '0-9',
          l10n.vaultDigits,
          selected: recipe.digits,
          change: (selected) => recipe.copyWith(digits: selected),
        ),
        kind(
          '#?!',
          l10n.vaultSymbols,
          selected: recipe.symbols,
          change: (selected) => recipe.copyWith(symbols: selected),
        ),
      ],
    );
  }
}
