import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/panel_tab.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// Previous, next and reload for an open page, in its selected tab, where
/// the other tabs show their title (see `docs/specifications/browser.md`).
class BrowserTabNavigation extends ConsumerWidget {
  const BrowserTabNavigation({required this.windowId, super.key});

  final ApplicationTileId windowId;

  static const double _buttonWidth = 40;

  /// The width of the three buttons.
  static const double width = 3 * _buttonWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only what the buttons show: not every load progress.
    final (canGoBack, canGoForward, canReload) = ref.watch(
      browserPageStateProvider(windowId).select(
        (page) => (
          page?.canGoBack ?? false,
          page?.canGoForward ?? false,
          page != null && !page.hasCrashed,
        ),
      ),
    );
    Widget button({
      required IconData icon,
      required String tooltip,
      required Future<void> Function(ApplicationTileId) action,
      bool enabled = true,
    }) => SizedBox(
      width: _buttonWidth,
      child: IconButton(
        visualDensity: VisualDensity.compact,
        iconSize: tabIconSize,
        tooltip: tooltip,
        onPressed: enabled ? () => unawaited(action(windowId)) : null,
        icon: ShellIcon(icon, size: tabIconSize),
      ),
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        button(
          icon: MdiIcons.arrowLeft,
          tooltip: context.l10n.previous,
          action: BrowserPages.back,
          enabled: canGoBack,
        ),
        button(
          icon: MdiIcons.arrowRight,
          tooltip: context.l10n.next,
          action: BrowserPages.forward,
          enabled: canGoForward,
        ),
        button(
          icon: MdiIcons.reload,
          tooltip: context.l10n.browserReload,
          action: BrowserPages.reload,
          enabled: canReload,
        ),
      ],
    );
  }
}
