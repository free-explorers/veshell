import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/widget/vault_account_list.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// What belongs to the list of [windowId]'s accounts: a click on the key
/// closes it as a click outside would, without opening it again.
Object _tapGroup(ApplicationTileId windowId) => (BrowserTabLogins, windowId);

/// The key in Browser tile [windowId]'s tab telling that an account is
/// available for the login its page shows, with their number, or that one may
/// be; it opens their list ([BrowserTabLogins]). Nothing otherwise.
class BrowserLoginButton extends ConsumerWidget {
  const BrowserLoginButton({required this.windowId, this.color, super.key});

  final ApplicationTileId windowId;

  /// The color of the tab's buttons, when not the theme's.
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(browserLoginNoticeProvider(windowId)).value;
    // The page may have gone while its accounts were looked for.
    if (notice == null ||
        notice.site != ref.watch(browserLoginSiteProvider(windowId))) {
      return const SizedBox.shrink();
    }
    final accounts = notice.accounts;
    const key = ShellIcon(MdiIcons.keyVariant, size: 18);
    return TapRegion(
      groupId: _tapGroup(windowId),
      child: IconButton(
        visualDensity: VisualDensity.compact,
        color: color,
        tooltip: accounts == null
            ? context.l10n.vaultFillLogin
            : context.l10n.vaultAccountsAvailable(accounts),
        onPressed: () =>
            ref.read(browserLoginListProvider(windowId).notifier).toggle(),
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
  }
}

/// The accounts to fill the login of Browser tile [windowId]'s page with,
/// attached below its tab as its address entry is (`BrowserTabAddressEntry`).
class BrowserTabLogins extends HookConsumerWidget {
  const BrowserTabLogins({required this.windowId, super.key});

  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = ref.watch(browserLoginListProvider(windowId));
    final site = ref.watch(browserLoginSiteProvider(windowId));
    final link = ref.watch(browserTabLinkProvider(windowId));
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

    void hide() => ref.read(browserLoginListProvider(windowId).notifier).hide();

    return OverlayPortal(
      controller: controller,
      overlayChildBuilder: (context) => Align(
        alignment: Alignment.topLeft,
        child: CompositedTransformFollower(
          link: link,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomLeft,
          offset: const Offset(0, 4),
          child: SizedBox(
            width: VaultAccountList.width,
            child: TapRegion(
              groupId: _tapGroup(windowId),
              onTapOutside: (_) => hide(),
              child: Consumer(
                builder: (context, ref, _) {
                  final isPrivate = ref.watch(
                    applicationTileStateProvider(windowId).select(
                      (window) => switch (window.native?.state) {
                        BrowserNativeState(:final private) => private,
                        _ => false,
                      },
                    ),
                  );
                  final isIgnored = ref.watch(
                    vaultIgnoredSitesProvider.select(
                      (sites) => sites.contains(site),
                    ),
                  );
                  return VaultAccountList(
                    tile: windowId,
                    site: site,
                    onClose: hide,
                    // Nothing is written down of a private page.
                    onIgnore: isPrivate || isIgnored
                        ? null
                        : () {
                            hide();
                            setVaultSiteIgnored(ref, site, ignored: true);
                          },
                  );
                },
              ),
            ),
          ),
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}

/// The Web tile [windowId]'s tab menu entry opening the accounts for the login
/// its page shows, announced or not; nothing without one.
class BrowserFillLoginMenuItem extends ConsumerWidget {
  const BrowserFillLoginMenuItem({required this.windowId, super.key});

  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(browserLoginSiteProvider(windowId)).isEmpty) {
      return const SizedBox.shrink();
    }
    // The menu closes, and this entry goes, before its action runs.
    final list = ref.read(browserLoginListProvider(windowId).notifier);
    return MenuItemButton(
      leadingIcon: const ShellIcon(MdiIcons.keyVariant),
      onPressed: list.show,
      child: Text(context.l10n.vaultFillLogin),
    );
  }
}
