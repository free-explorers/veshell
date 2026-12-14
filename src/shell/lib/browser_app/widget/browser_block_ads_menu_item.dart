import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// The Web tile [windowId]'s tab menu entry turning the ad blocker off, or on
/// again, for this tile alone; nothing on a new page, nor while the setting
/// turns it off everywhere.
class BrowserBlockAdsMenuItem extends ConsumerWidget {
  const BrowserBlockAdsMenuItem({required this.windowId, super.key});

  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(
      applicationTileStateProvider(
        windowId,
      ).select((window) => window.native?.state),
    );
    if (state is! BrowserNativeState ||
        state.url.isEmpty ||
        !ref.watch(browserBlockAdsProvider)) {
      return const SizedBox.shrink();
    }
    final blockAds = !state.blockAds;
    // The menu closes, and this entry goes, before its action runs.
    final tile = ref.read(applicationTileStateProvider(windowId).notifier);
    return MenuItemButton(
      leadingIcon: ShellIcon(
        blockAds ? MdiIcons.shieldCheckOutline : MdiIcons.shieldOffOutline,
      ),
      onPressed: () {
        tile.updateNativeState(state.copyWith(blockAds: blockAds));
        unawaited(BrowserPages.blockAds(windowId, blockAds: blockAds));
      },
      child: Text(
        blockAds
            ? context.l10n.browserTurnOnAdBlocker
            : context.l10n.browserTurnOffAdBlocker,
      ),
    );
  }
}
