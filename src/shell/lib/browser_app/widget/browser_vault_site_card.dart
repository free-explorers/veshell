import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/tile_question.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/widget/vault_account_list.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// Offers to add the site of Web tile [windowId]'s page to the entry found
/// by search that filled it ([VaultSiteOfferState]). The page goes on
/// meanwhile: the offer waits for a click, until answered.
class BrowserVaultSiteCard extends HookConsumerWidget {
  const BrowserVaultSiteCard({
    required this.windowId,
    required this.offer,
    super.key,
  });

  final ApplicationTileId windowId;
  final VaultSiteOffer offer;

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
        // The tab's key counts it now.
        ref.invalidate(browserLoginNoticeProvider(windowId));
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
      title: l10n.vaultAddSite(vaultSiteLabel(offer.site), offer.title),
      content: Text(
        error.value ?? l10n.vaultAddSiteDetail,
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
