import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The Web tile [windowId]'s tab menu entry saving its open page in the
/// user's downloads; nothing without one.
class BrowserSavePageMenuItem extends ConsumerWidget {
  const BrowserSavePageMenuItem({required this.windowId, super.key});

  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOpen = ref.watch(
      browserPageStateProvider(windowId).select(
        (page) => page != null && page.uri.isNotEmpty && !page.hasCrashed,
      ),
    );
    if (!isOpen) {
      return const SizedBox.shrink();
    }
    return MenuItemButton(
      leadingIcon: const ShellIcon(MdiIcons.contentSaveOutline),
      onPressed: () => unawaited(BrowserPages.save(windowId)),
      child: Text(context.l10n.browserSavePage),
    );
  }
}
