import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/widget/vault_account_list.dart';
import 'package:shell/vault/widget/vault_address_list.dart';
import 'package:shell/vault/widget/vault_site_card.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The accounts to type into [window], the window of tile [tile] whose
/// application is [appId], shown over it once asked for
/// ([VaultWindowLoginList]). [windowFocus] is the window's focus node: it gets
/// the keyboard back when the list closes, and before a login is typed.
class VaultWindowLogins extends ConsumerWidget {
  const VaultWindowLogins({
    required this.tile,
    required this.window,
    required this.appId,
    required this.windowFocus,
    super.key,
  });

  final ApplicationTileId tile;
  final MetaWindowId window;
  final String? appId;
  final FocusNode windowFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = ref.watch(vaultWindowLoginListProvider(tile));
    final appId = this.appId;
    final entry = appId == null || appId.isEmpty
        ? null
        : ref.watch(localizedDesktopEntryForIdProvider(appId)).value;
    final address = entry == null ? null : vaultAppAddress(entry);
    final name = entry?.entries[DesktopEntryKey.name.string] ?? appId ?? '';
    final offer = ref.watch(vaultSiteOfferStateProvider(tile));
    if (!shown) {
      // The entry found by search that typed the login may take the
      // application.
      return offer == null || offer.site != address
          ? const SizedBox.shrink()
          : Align(
              alignment: Alignment.topCenter,
              child: VaultSiteCard(
                key: ValueKey(offer),
                windowId: tile,
                offer: offer,
                siteName: name,
              ),
            );
    }

    void hide() {
      ref.read(vaultWindowLoginListProvider(tile).notifier).hide();
      windowFocus.requestFocus();
    }

    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SizedBox(
          width: VaultAccountList.width,
          child: TapRegion(
            onTapOutside: (_) => hide(),
            child: VaultAccountList(
              // Another application's accounts are another list.
              key: ValueKey((window, address)),
              tile: tile,
              window: window,
              // An application without its desktop file is in no entry:
              // its accounts are searched for.
              site: address ?? '',
              siteName:
                  entry?.entries[DesktopEntryKey.name.string] ?? appId ?? '',
              onType: windowFocus.requestFocus,
              onClose: hide,
            ),
          ),
        ),
      ),
    );
  }
}
