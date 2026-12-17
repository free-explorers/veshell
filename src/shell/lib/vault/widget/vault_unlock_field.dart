import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/form/password_field.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';

/// Opens [provider]'s locked vault: takes its master password, or lets its
/// manager ask for it.
class VaultUnlockField extends HookConsumerWidget {
  const VaultUnlockField({
    required this.provider,
    required this.unlock,
    this.autofocus = false,
    super.key,
  });

  final String provider;
  final VaultUnlock unlock;

  /// Takes the keyboard as it appears.
  final bool autofocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final name = vaultName(ref.watch(vaultProfileProvider(provider)));
    final password = useTextEditingController();
    final focusNode = useFocusNode();
    final isBusy = useState(false);
    final error = useState<VaultError?>(null);

    useEffect(() {
      if (autofocus) {
        focusNode.requestFocus();
      }
      return null;
    }, const []);

    Future<void> submit() async {
      if (isBusy.value) {
        return;
      }
      final typed = unlock == VaultUnlock.password ? password.text : null;
      if (typed != null && typed.isEmpty) {
        return;
      }
      isBusy.value = true;
      error.value = null;
      try {
        await ref
            .read(vaultsProvider.notifier)
            .unlock(provider, password: typed);
      } on PlatformException catch (failure) {
        if (context.mounted) {
          error.value = VaultError.byCode(failure.code);
        }
      } finally {
        if (context.mounted) {
          isBusy.value = false;
          password.clear();
          if (unlock == VaultUnlock.password) {
            focusNode.requestFocus();
          }
        }
      }
    }

    final message = switch (error.value) {
      null => null,
      VaultError.wrongPassword => l10n.wifiWrongPassword,
      VaultError.denied => l10n.vaultDenied(name),
      _ => l10n.vaultUnavailable(name),
    };
    final button = FilledButton.tonal(
      onPressed: isBusy.value ? null : submit,
      child: isBusy.value
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(l10n.lockScreenUnlock),
    );
    // The vault's row, above it, says it is locked.
    if (unlock == VaultUnlock.manager) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: message == null
                  ? const SizedBox.shrink()
                  : Text(
                      message,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
            ),
            button,
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: PasswordField(
              controller: password,
              focusNode: focusNode,
              readOnly: isBusy.value,
              onSubmitted: (_) => submit(),
              labelText: l10n.vaultMasterPassword,
              errorText: message,
            ),
          ),
          const SizedBox(width: 8),
          // Centred on the field, its error under it.
          Padding(padding: const EdgeInsets.only(top: 8), child: button),
        ],
      ),
    );
  }
}
