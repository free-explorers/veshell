import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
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
    if (unlock == VaultUnlock.manager) {
      return ListTile(
        leading: const ShellIcon(MdiIcons.lockOutline),
        title: Text(l10n.vaultLocked(name)),
        subtitle: message == null ? null : Text(message),
        trailing: button,
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.vaultLocked(name)),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: password,
                  focusNode: focusNode,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  readOnly: isBusy.value,
                  onSubmitted: (_) => submit(),
                  decoration: InputDecoration(
                    isDense: true,
                    border: const OutlineInputBorder(),
                    labelText: l10n.vaultMasterPassword,
                    errorText: message,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              button,
            ],
          ),
        ],
      ),
    );
  }
}
