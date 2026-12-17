import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/widget/card_header.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/expandable_row.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_browser.dart';

/// The Passwords card, once a vault is added (from the settings).
Widget? vaultSection(WidgetRef ref) {
  final beingAdded = ref.watch(vaultBeingAddedProvider);
  final hasVault = ref
      .watch(vaultProfilesProvider)
      .any((profile) => profile.id != beingAdded);
  return hasVault ? const VaultControl() : null;
}

/// The vaults the user added, one row each, under the card's header. A row
/// opens alone as a card of its own on its vault ([ExpandableRow], as
/// Volume's rows do), opened then browsed ([VaultBrowser]); closing the
/// vault closes it, the rest of the card staying where it is.
class VaultControl extends HookConsumerWidget {
  const VaultControl({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final beingAdded = ref.watch(vaultBeingAddedProvider);
    final profiles = [
      for (final profile in ref.watch(vaultProfilesProvider))
        if (profile.id != beingAdded) profile,
    ];
    final vaults = ref.watch(vaultsProvider);
    // What each vault is, once the card shows it.
    final ids = profiles.map((profile) => profile.id).join(',');
    useEffect(() {
      final notifier = ref.read(vaultsProvider.notifier);
      for (final profile in profiles) {
        if (ref.read(vaultsProvider)[profile.id] == null) {
          unawaited(
            notifier.refresh(profile.id).then<void>((_) {}, onError: (_) {}),
          );
        }
      }
      return null;
    }, [ids]);
    // The opened row is a route over the screen: its screen given again.
    final screenId = CurrentScreenId.maybeOf(context);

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
            ExpandableRow(
              key: ValueKey(profile.id),
              builder: (context, {required isExpanded}) {
                final container = ExpandableContainer.of(context);
                if (!isExpanded) {
                  return VaultProfileItem(
                    profile: profile,
                    vault: vaults[profile.id],
                    onTap: container.expand,
                  );
                }
                final browser = VaultBrowser(
                  initialVault: profile.id,
                  onClose: container.collapse,
                  // A shade lighter than the opened row.
                  bodyColor: Theme.of(context).colorScheme.surfaceContainer,
                );
                return screenId == null
                    ? browser
                    : CurrentScreenId(screenId: screenId, child: browser);
              },
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
