import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/tile_question.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/widget/vault_account_list.dart';
import 'package:shell/vault/widget/vault_address_list.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// Offers to add the site of tile [windowId]'s page, or the application of
/// its window, to the entry found by search that filled it
/// ([VaultSiteOfferState]). The tile goes on meanwhile: the offer waits for a
/// click, until answered.
class VaultSiteCard extends HookConsumerWidget {
  const VaultSiteCard({
    required this.windowId,
    required this.offer,
    this.siteName,
    this.onAdded,
    super.key,
  });

  final ApplicationTileId windowId;
  final VaultSiteOffer offer;

  /// What the user calls the site, when not its address: an application's
  /// name.
  final String? siteName;

  /// Told once the entry has the site.
  final VoidCallback? onAdded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final isBusy = useState(false);
    final error = useState<String?>(null);
    final offers = ref.read(vaultSiteOfferStateProvider(windowId).notifier);

    Future<void> add() async {
      isBusy.value = true;
      error.value = null;
      try {
        await addVaultEntrySite(ref, offer.provider, offer.account, offer.site);
        onAdded?.call();
        offers.dismiss();
      } on PlatformException catch (exception) {
        if (context.mounted) {
          isBusy.value = false;
          error.value = switch (VaultError.byCode(exception.code)) {
            VaultError.readOnly => l10n.vaultEntryReadOnly,
            _ => l10n.vaultCannotSave,
          };
        }
      }
    }

    return TileQuestionCard(
      title: l10n.vaultAddSite(
        siteName ?? vaultSiteLabel(offer.site),
        offer.title,
      ),
      content: Text(
        error.value ??
            (vaultAddressApp(offer.site) == null
                ? l10n.vaultAddSiteDetail
                : l10n.vaultAddAppDetail),
        style: error.value == null
            ? null
            : TextStyle(color: Theme.of(context).colorScheme.error),
      ),
      actions: [
        TextButton(
          onPressed: isBusy.value ? null : offers.dismiss,
          child: Text(l10n.notNow),
        ),
        FilledButton(
          onPressed: isBusy.value ? null : add,
          child: Text(l10n.add),
        ),
      ],
    );
  }
}
