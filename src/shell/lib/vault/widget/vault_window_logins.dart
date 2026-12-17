import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/shared/widget/panel_tab.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_account_list.dart';
import 'package:shell/vault/widget/vault_address_list.dart';
import 'package:shell/vault/widget/vault_site_card.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The accounts to type into [window], the window of tile [tile] whose
/// application is [appId], shown over it once asked for
/// ([VaultWindowLoginList]). [windowFocus] is the window's focus node: it gets
/// the keyboard back when the list closes, and before a login is typed.
class VaultWindowLogins extends HookConsumerWidget {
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
    final link = ref.watch(vaultTabLinkProvider(tile));
    final controller = useMemoized(OverlayPortalController.new);
    useEffect(() {
      // After the frame: the portal is laid out with the tile.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (shown) {
          controller.show();
        } else if (controller.isShowing) {
          controller.hide();
        }
      });
      return null;
    }, [shown]);
    final appId = this.appId;
    final entry = appId == null || appId.isEmpty
        ? null
        : ref.watch(localizedDesktopEntryForIdProvider(appId)).value;
    final address = entry == null ? null : vaultAppAddress(entry);
    final name = entry?.entries[DesktopEntryKey.name.string] ?? appId ?? '';
    final offer = ref.watch(vaultSiteOfferStateProvider(tile));
    // The entry found by search that typed the login may take the
    // application.
    final card = !shown && offer != null && offer.site == address
        ? Align(
            alignment: Alignment.topCenter,
            child: VaultSiteCard(
              key: ValueKey(offer),
              windowId: tile,
              offer: offer,
              siteName: name,
            ),
          )
        : const SizedBox.shrink();

    void hide() {
      ref.read(vaultWindowLoginListProvider(tile).notifier).hide();
      windowFocus.requestFocus();
    }

    final list = SizedBox(
      width: VaultAccountList.width,
      child: TapRegion(
        groupId: _tapGroup(tile),
        onTapOutside: (_) => hide(),
        // Its tooltips float in an overlay of its own: one above the
        // follower cannot place them, the follower being placed only once
        // laid out.
        child: Overlay.wrap(
          alwaysSizeToContent: true,
          clipBehavior: Clip.none,
          child: VaultAccountList(
            // Another application's accounts are another list.
            key: ValueKey((window, address)),
            tile: tile,
            window: window,
            // An application without its desktop file is in no entry: its
            // accounts are searched for.
            site: address ?? '',
            siteName: name,
            onType: windowFocus.requestFocus,
            onClose: hide,
          ),
        ),
      ),
    );
    return OverlayPortal(
      controller: controller,
      overlayChildBuilder: (context) => link.leader == null
          // No tab shown: over the window, at its top.
          ? Align(
              alignment: Alignment.topCenter,
              child: Padding(padding: const EdgeInsets.all(16), child: list),
            )
          : Align(
              alignment: Alignment.topLeft,
              child: CompositedTransformFollower(
                link: link,
                showWhenUnlinked: false,
                targetAnchor: Alignment.bottomLeft,
                offset: const Offset(0, 4),
                child: list,
              ),
            ),
      child: card,
    );
  }
}

/// What belongs to the list of tile [tile]'s accounts: a click on the key
/// closes it as a click outside would, without opening it again.
Object _tapGroup(ApplicationTileId tile) => (VaultWindowLogins, tile);

/// Marks where tile [tile]'s tab is, for its accounts to attach below it
/// ([VaultWindowLogins]).
class VaultTabAnchor extends ConsumerWidget {
  const VaultTabAnchor({required this.tile, required this.child, super.key});

  final ApplicationTileId tile;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      CompositedTransformTarget(
        link: ref.watch(vaultTabLinkProvider(tile)),
        child: child,
      );
}

/// The key in tile [tile]'s tab while the password field of its window, or
/// of its dialog, [windows], has the keyboard, as its application [appId]
/// says through text-input; with the number of its accounts, as Web's tab
/// shows a page's ([vaultWindowAccountCountProvider]). Nothing when none is
/// known. It opens and closes the accounts ([VaultWindowLogins]).
class VaultWindowLoginButton extends ConsumerWidget {
  const VaultWindowLoginButton({
    required this.tile,
    required this.windows,
    required this.appId,
    this.color,
    this.width,
    super.key,
  });

  final ApplicationTileId tile;
  final Set<MetaWindowId> windows;
  final String? appId;

  /// The color of the tab's buttons, when not the theme's.
  final Color? color;

  /// The width of the tab's buttons, when it has one.
  final double? width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The compositor says which password field has the keyboard on the
    // vaults' channel.
    ref.listen(vaultsProvider, (_, _) {});
    final field = ref.watch(vaultPasswordFieldProvider);
    if (field == null ||
        !windows.contains(field) ||
        ref.watch(enabledVaultsProvider).isEmpty) {
      return const SizedBox.shrink();
    }
    final appId = this.appId;
    final entry = appId == null || appId.isEmpty
        ? null
        : ref.watch(localizedDesktopEntryForIdProvider(appId)).value;
    // An application without its desktop file is in no entry: only a search
    // tells.
    final address = entry == null ? null : vaultAppAddress(entry);
    final int? accounts;
    if (address == null) {
      accounts = null;
    } else {
      final count = ref.watch(vaultWindowAccountCountProvider(field, address));
      if (!count.hasValue) {
        return const SizedBox.shrink();
      }
      accounts = count.value;
    }
    if (accounts == 0) {
      return const SizedBox.shrink();
    }
    const key = ShellIcon(MdiIcons.keyVariant, size: tabIconSize);
    final button = TapRegion(
      groupId: _tapGroup(tile),
      child: IconButton(
        key: const ValueKey('vault-window-login'),
        visualDensity: VisualDensity.compact,
        color: color,
        tooltip: accounts == null
            ? context.l10n.vaultFillLogin
            : context.l10n.vaultAccountsAvailable(accounts),
        onPressed: () =>
            ref.read(vaultWindowLoginListProvider(tile).notifier).toggle(),
        icon: SizedBox.square(
          dimension: 22,
          child: Center(
            child: accounts == null
                ? key
                : Badge.count(
                    count: accounts,
                    // Beside the key rather than over it.
                    offset: const Offset(8, -6),
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    textColor: Theme.of(context).colorScheme.onPrimary,
                    child: key,
                  ),
          ),
        ),
      ),
    );
    return SizedBox(width: width, child: button);
  }
}
