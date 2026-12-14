import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_permissions.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// The Web tile [windowId]'s tab menu entry forgetting what its site was
/// answered for good: it has to ask again. Nothing while it was answered
/// nothing.
class BrowserPermissionsMenuItem extends ConsumerWidget {
  const BrowserPermissionsMenuItem({required this.windowId, super.key});

  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(
      applicationTileStateProvider(
        windowId,
      ).select((window) => window.native?.state),
    );
    final uri = state is BrowserNativeState ? Uri.tryParse(state.url) : null;
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return const SizedBox.shrink();
    }
    final origin = uri.origin;
    if (!ref.watch(browserPermissionsProvider).sites.containsKey(origin)) {
      return const SizedBox.shrink();
    }
    final permissions = ref.read(browserPermissionsProvider.notifier);
    return MenuItemButton(
      leadingIcon: const ShellIcon(MdiIcons.shieldRefreshOutline),
      onPressed: () => permissions.forget(origin),
      child: Text(context.l10n.browserForgetPermissions),
    );
  }
}
