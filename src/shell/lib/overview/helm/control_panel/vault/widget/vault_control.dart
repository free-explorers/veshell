import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/widget/card_header.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/expandable_container.dart';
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

/// The vaults the user added, one row each, under the card's header. The
/// card rises over the screen on the vault chosen ([VaultBrowser]), opened
/// then browsed; its way back leads to the vaults again.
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
    // The vault the raised card starts on.
    final opened = useRef<String?>(null);
    // The raised card is a route over the screen: its screen given again.
    final screenId = CurrentScreenId.maybeOf(context);

    return ExpandableContainer(
      builder: (context, {required isExpanded}) {
        final container = ExpandableContainer.of(context);
        final column = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HelmCardHeader(
              icon: const ShellIcon(MdiIcons.keyVariant),
              title: context.l10n.passwords,
            ),
            if (isExpanded)
              // A shade lighter than the raised card; a Material, so the
              // rows' ink paints on it.
              Flexible(
                child: Material(
                  color: Theme.of(context).colorScheme.surfaceContainer,
                  child: VaultBrowser(
                    key: ValueKey(opened.value),
                    initialVault: opened.value,
                    onClose: container.collapse,
                  ),
                ),
              )
            else ...[
              for (final profile in profiles)
                VaultProfileItem(
                  key: ValueKey(profile.id),
                  profile: profile,
                  vault: vaults[profile.id],
                  onTap: () {
                    opened.value = profile.id;
                    container.expand();
                  },
                ),
              const SizedBox(height: 8),
            ],
          ],
        );
        final card = Card(
          elevation: isExpanded ? 3 : null,
          clipBehavior: Clip.antiAlias,
          child: isExpanded
              ? column
              // Lowered, it flies back from the raised card's size, which
              // may be smaller: clipped, rather than overflowing.
              : SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: column,
                ),
        );
        return screenId == null
            ? card
            : CurrentScreenId(screenId: screenId, child: card);
      },
    );
  }
}
