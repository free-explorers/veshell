import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';

/// The Web tile [windowId]'s tab menu entry making it private, or no longer.
/// An open page asks first, as it loads again; nothing for a page shown over
/// another tile, which is private as that one is.
class BrowserPrivateMenuItem extends ConsumerWidget {
  const BrowserPrivateMenuItem({required this.windowId, super.key});

  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(hostOfTileProvider(windowId)) != null) {
      return const SizedBox.shrink();
    }
    final (:private, :hasPage) = ref.watch(
      applicationTileStateProvider(windowId).select(
        (window) => (
          private: window.private,
          hasPage: switch (window.native?.state) {
            BrowserNativeState(:final url) => window.isOpen && url.isNotEmpty,
            _ => false,
          },
        ),
      ),
    );
    // The menu closes, and this entry goes, before its action runs.
    final tile = ref.read(applicationTileStateProvider(windowId).notifier);
    final question = ref.read(
      browserPrivacyQuestionProvider(windowId).notifier,
    );
    return MenuItemButton(
      leadingIcon: const ShellIcon(MdiIcons.incognito),
      trailingIcon: private
          ? ShellIcon(
              MdiIcons.check,
              size: 18,
              color: Theme.of(context).colorScheme.primary,
            )
          : null,
      onPressed: () =>
          hasPage ? question.ask() : tile.setPrivate(private: !private),
      child: Text(context.l10n.browserPrivate),
    );
  }
}
