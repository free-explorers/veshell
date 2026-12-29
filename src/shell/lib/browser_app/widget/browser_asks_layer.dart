import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/provider/browser_asks.dart';
import 'package:shell/browser_app/widget/browser_ask_menu.dart';
import 'package:shell/browser_app/widget/browser_permission_card.dart';
import 'package:shell/browser_app/widget/browser_question.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// What Web tile [windowId]'s page asks, over the page (see
/// `docs/specifications/browser.md`): one question at a time, which the page
/// waits for; beside it, the permission it would like, and its menu or list.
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
        if (permission != null)
          Align(
            key: ValueKey(permission.id),
            alignment: Alignment.topCenter,
            child: BrowserPermissionCard(asked: permission),
          ),
        if (question != null)
          BrowserQuestion(
            key: ValueKey(question.id),
            asked: question,
            focusNode: focusNode,
          ),
      ],
    );
  }
}
