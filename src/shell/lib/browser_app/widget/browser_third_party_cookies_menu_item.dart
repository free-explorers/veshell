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

/// The Web tile [windowId]'s tab menu entry allowing third-party cookies, or
/// blocking them again, for this tile alone; nothing on a new page, nor while
/// the setting is not to refuse those cookies alone.
class BrowserThirdPartyCookiesMenuItem extends ConsumerWidget {
  const BrowserThirdPartyCookiesMenuItem({required this.windowId, super.key});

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
        ref.watch(browserCookiePolicyProvider) !=
            BrowserCookiePolicy.noThirdParty) {
      return const SizedBox.shrink();
    }
    final allowed = !state.thirdPartyCookies;
    // The menu closes, and this entry goes, before its action runs.
    final tile = ref.read(applicationTileStateProvider(windowId).notifier);
    return MenuItemButton(
      leadingIcon: ShellIcon(allowed ? MdiIcons.cookie : MdiIcons.cookieOff),
      onPressed: () {
        tile.updateNativeState(state.copyWith(thirdPartyCookies: allowed));
        unawaited(BrowserPages.thirdPartyCookies(windowId, allowed: allowed));
      },
      child: Text(
        allowed
            ? context.l10n.browserAllowThirdPartyCookies
            : context.l10n.browserBlockThirdPartyCookies,
      ),
    );
  }
}
