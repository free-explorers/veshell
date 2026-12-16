import 'dart:async';

import 'package:flutter/services.dart';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/widget/search/settings/setting_value_editor.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/settings/vault_keepass_files.dart';
import 'package:shell/vault/widget/settings/vault_sign_in_dialog.dart';

/// Trailing summary of the `passwordManagers.providers` property.
class VaultProvidersValue extends ConsumerWidget {
  const VaultProvidersValue({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(enabledVaultsProvider);
    return Text(
      enabled.isEmpty ? context.l10n.none : enabled.map(vaultName).join(', '),
    );
  }
}

/// Turns the password managers on or off, and says what each is ready for, or
/// what it needs.
class VaultProvidersEditor extends HookConsumerWidget
    implements SettingPropertyValueEditor<List<String>> {
  const VaultProvidersEditor({
    required this.path,
    required this.property,
    super.key,
  });

  @override
  final String path;

  @override
  final SettingProperty<List<String>> property;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(enabledVaultsProvider);
    final vaults = ref.watch(vaultsProvider);
    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) {
          return;
        }
        for (final provider in enabled) {
          unawaited(
            ref
                .read(vaultsProvider.notifier)
                .refresh(provider)
                .then<void>((_) {}, onError: (_) {}),
          );
        }
      });
      return null;
    }, [enabled.join(',')]);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final provider in vaultProviders) ...[
          SwitchListTile(
            title: Text(vaultName(provider)),
            subtitle: Text(
              _subtitle(
                context.l10n,
                provider,
                enabled.contains(provider) ? vaults[provider]?.status : null,
              ),
            ),
            value: enabled.contains(provider),
            onChanged: (value) =>
                setVaultEnabled(ref, provider, enabled: value),
          ),
          if (enabled.contains(provider))
            if (provider == 'keepass')
              const VaultKeePassFiles()
            else if (vaults[provider] case final vault?
                when vault.capabilities?.signIn ?? false)
              _Account(provider: provider, status: vault.status),
        ],
      ],
    );
  }

  /// Its vault's state once usable, else how to make it so.
  String _subtitle(
    AppLocalizations l10n,
    String provider,
    VaultStatus? status,
  ) {
    final setup = vaultSetup(l10n, provider) ?? '';
    return switch (status) {
      null => setup,
      // The database row below already says that none is chosen.
      VaultStatus.notSignedIn when provider == 'keepass' => setup,
      VaultStatus.ready ||
      VaultStatus.locked => vaultStatusLabel(l10n, provider, status),
      _ => '${vaultStatusLabel(l10n, provider, status)}. $setup',
    };
  }
}

/// Signs in to [provider]'s account, or out of it.
class _Account extends HookConsumerWidget {
  const _Account({required this.provider, required this.status});

  final String provider;
  final VaultStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final isBusy = useState(false);
    final button = switch (status) {
      VaultStatus.notSignedIn => FilledButton.tonal(
        onPressed: () => showDialog<void>(
          context: context,
          builder: (context) => VaultSignInDialog(provider: provider),
        ),
        child: Text(l10n.vaultSignIn),
      ),
      VaultStatus.locked || VaultStatus.ready => TextButton(
        onPressed: isBusy.value
            ? null
            : () async {
                isBusy.value = true;
                try {
                  await ref.read(vaultsProvider.notifier).signOut(provider);
                } on PlatformException {
                  // Its status stays as it was.
                } finally {
                  if (context.mounted) {
                    isBusy.value = false;
                  }
                }
              },
        child: Text(l10n.vaultSignOut),
      ),
      _ => const SizedBox.shrink(),
    };
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
      child: Align(alignment: AlignmentDirectional.centerEnd, child: button),
    );
  }
}
