import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/provider/browser_asks.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/browser_app/widget/browser_ask_menu.dart';
import 'package:shell/browser_app/widget/browser_permission_card.dart';
import 'package:shell/browser_app/widget/browser_question.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/widget/vault_site_card.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// What Web tile [windowId]'s page asks, over the page (see
/// `docs/specifications/browser.md`): one question at a time, which the page
/// waits for; beside it, the permission it would like, and its menu or list;
/// the site to add to the entry found by search that filled it, after the
/// permission.
///
/// [focusNode] is the tile's: the page has the keyboard while it has.
class BrowserAsksLayer extends ConsumerWidget {
  const BrowserAsksLayer({
    required this.windowId,
    required this.focusNode,
    super.key,
  });

  final ApplicationTileId windowId;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asks = ref.watch(browserAsksOfProvider(windowId));
    final question = asks
        .where(
          (asked) => switch (asked.ask) {
            BrowserAlertAsk() ||
            BrowserConfirmAsk() ||
            BrowserPromptAsk() ||
            BrowserLeaveAsk() ||
            BrowserAuthAsk() => true,
            BrowserPermissionAsk() ||
            BrowserFilesAsk() ||
            BrowserSaveAsk() ||
            BrowserSelectAsk() ||
            BrowserMenuAsk() => false,
          },
        )
        .firstOrNull;
    final permission = asks
        .where((asked) => asked.ask is BrowserPermissionAsk)
        .firstOrNull;
    // A private page's site is not written anywhere.
    final siteOffer =
        ref.read(browserAsksProvider.notifier).isPrivate(windowId.uuid)
        ? null
        : ref.watch(vaultSiteOfferStateProvider(windowId));
    final menu = asks
        .where(
          (asked) =>
              asked.ask is BrowserSelectAsk || asked.ask is BrowserMenuAsk,
        )
        .lastOrNull;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (menu != null)
          BrowserAskMenu(
            key: ValueKey(menu.id),
            asked: menu,
            focusNode: focusNode,
          ),
        if (siteOffer != null && permission == null)
          Align(
            alignment: Alignment.topCenter,
            child: VaultSiteCard(
              key: ValueKey(siteOffer),
              windowId: windowId,
              offer: siteOffer,
              // The tab's key counts it now.
              onAdded: () =>
                  ref.invalidate(browserLoginNoticeProvider(windowId)),
            ),
          ),
        if (permission != null)
          _OverDialogs(
            key: ValueKey(permission.id),
            enabled: permission.popup,
            child: Align(
              alignment: Alignment.topCenter,
              child: BrowserPermissionCard(asked: permission),
            ),
          ),
        if (question != null)
          _OverDialogs(
            key: ValueKey(question.id),
            enabled: question.popup,
            child: BrowserQuestion(asked: question, focusNode: focusNode),
          ),
      ],
    );
  }
}

/// [child] over the tile, and, when [enabled], over the tile's dialogs too:
/// one of them asks, and they cover the tile.
class _OverDialogs extends HookWidget {
  const _OverDialogs({required this.enabled, required this.child, super.key});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final controller = useMemoized(OverlayPortalController.new);
    final link = useMemoized(LayerLink.new);
    useEffect(() {
      if (enabled) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            controller.show();
          }
        });
      }
      return null;
    }, const []);
    if (!enabled) {
      return child;
    }
    return LayoutBuilder(
      builder: (context, constraints) => CompositedTransformTarget(
        link: link,
        child: OverlayPortal(
          controller: controller,
          overlayChildBuilder: (context) => Align(
            alignment: Alignment.topLeft,
            child: CompositedTransformFollower(
              link: link,
              showWhenUnlinked: false,
              child: SizedBox.fromSize(size: constraints.biggest, child: child),
            ),
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}
