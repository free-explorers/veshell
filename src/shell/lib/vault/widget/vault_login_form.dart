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
import 'package:shell/vault/widget/vault_password_generator.dart';

/// A new login of [site] in [provider]'s vault: its title ([siteName] at
/// first), user name and password, which may be generated. [onSaved] is given
/// the entry once written; [onCancel] goes back.
class VaultLoginForm extends HookConsumerWidget {
  const VaultLoginForm({
    required this.provider,
    required this.site,
    required this.siteName,
    required this.onSaved,
    required this.onCancel,
    this.header,
    super.key,
  });

  final String provider;

  /// What comes above the form: the vault, among several.
  final Widget? header;
  final String site;
  final String siteName;
  final ValueChanged<VaultEntry> onSaved;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final title = useTextEditingController(text: siteName);
    final userName = useTextEditingController();
    final userNameFocus = useFocusNode();
    // Asked for rather than `autofocus`: the field it replaces had the
    // keyboard, which would otherwise go back to the window behind.
    useEffect(() {
      userNameFocus.requestFocus();
      return null;
    }, const []);
    final password = useTextEditingController();
    final isObscured = useValueNotifier(true);
    final isBusy = useState(false);
    final error = useState<String?>(null);
    // How passwords are generated, shown once one was.
    final recipe = useState<PasswordRecipe?>(null);
    useListenable(title);
    useListenable(password);

    void generate(PasswordRecipe next) {
      recipe.value = next;
      password.text = generatePassword(next);
      isObscured.value = false;
    }

    bool canSave() =>
        title.text.trim().isNotEmpty &&
        password.text.isNotEmpty &&
        !isBusy.value;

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
            title: title.text.trim(),
            userName: userName.text,
            password: password.text,
            urls: [site],
          ),
        );
        if (context.mounted) {
          onSaved(saved);
        }
      } on PlatformException catch (failure) {
        if (context.mounted) {
          isBusy.value = false;
          error.value = switch (VaultError.byCode(failure.code)) {
            VaultError.readOnly => l10n.vaultEntryReadOnly,
            _ => l10n.vaultCannotSave,
          };
        }
      }
    }

    final form = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Text(
            l10n.vaultCreateLogin,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          TextField(
            key: const ValueKey('title'),
            controller: title,
            readOnly: isBusy.value,
            decoration: InputDecoration(labelText: l10n.vaultEntryTitle),
          ),
          TextField(
            key: const ValueKey('userName'),
            controller: userName,
            focusNode: userNameFocus,
            readOnly: isBusy.value,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: l10n.vaultUserName),
          ),
          if (recipe.value case final current?)
            PasswordRecipeRow(
              recipe: current,
              onChanged: isBusy.value ? null : generate,
            ),
          PasswordField(
            key: const ValueKey('password'),
            controller: password,
            isObscured: isObscured,
            readOnly: isBusy.value,
            style: const TextStyle(fontFamily: 'monospace'),
            labelText: l10n.password,
            errorText: error.value,
            onSubmitted: (_) => save(),
            actions: [
              IconButton(
                tooltip: l10n.vaultGeneratePassword,
                icon: const ShellIcon(MdiIcons.diceMultipleOutline),
                onPressed: isBusy.value
                    ? null
                    : () => generate(recipe.value ?? const PasswordRecipe()),
              ),
            ],
          ),
          FormActions(
            label: l10n.vaultSaveAndFill,
            onPressed: canSave() ? save : null,
            isBusy: isBusy.value,
            secondary: [
              TextButton(
                onPressed: isBusy.value ? null : onCancel,
                child: Text(l10n.cancel),
              ),
            ],
          ),
        ],
      ),
    );
    return switch (header) {
      final header? => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [header, form],
      ),
      null => form,
    };
  }
}
