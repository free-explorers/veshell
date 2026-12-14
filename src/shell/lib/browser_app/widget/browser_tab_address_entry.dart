import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/widget/browser_app.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// Marks where Browser tile [windowId]'s tab ([child]) is, for its address
/// entry ([BrowserTabAddressEntry]) to attach below it.
class BrowserTabAnchor extends ConsumerWidget {
  const BrowserTabAnchor({
    required this.windowId,
    required this.child,
    super.key,
  });

  final ApplicationTileId windowId;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      CompositedTransformTarget(
        link: ref.watch(browserTabLinkProvider(windowId)),
        child: child,
      );
}

/// The address entry of Browser tile [windowId]'s open page, attached below
/// its tab ([BrowserTabAnchor]) as the tab's menu is (see
/// `docs/specifications/browser.md`): `Ctrl+L`, `F6`, or a click on the
/// tab's icon. It shows the page's address, selected; Enter loads what was
/// typed, Escape or a click outside closes it.
///
/// It is built by the tile, not the tab: the tab bar takes no keyboard, and
/// the field must. It shows in the workspace's overlay, following the tab.
class BrowserTabAddressEntry extends HookConsumerWidget {
  const BrowserTabAddressEntry({required this.windowId, super.key});

  final ApplicationTileId windowId;

  /// The entry's width, as wide as a menu holding an address needs.
  static const double width = 560;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = ref.watch(browserAddressEntryProvider(windowId));
    final link = ref.watch(browserTabLinkProvider(windowId));
    final controller = useMemoized(OverlayPortalController.new);
    useEffect(() {
      // Shown or hidden after the frame: the portal is laid out with the tile.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (shown) {
          controller.show();
        } else if (controller.isShowing) {
          controller.hide();
        }
      });
      return null;
    }, [shown]);

    void hide() =>
        ref.read(browserAddressEntryProvider(windowId).notifier).hide();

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
            width: width,
            child: Consumer(
              builder: (context, ref, _) {
                final page = ref.watch(browserPageStateProvider(windowId));
                final state = ref.watch(
                  applicationTileStateProvider(
                    windowId,
                  ).select((window) => window.native?.state),
                );
                final url = state is BrowserNativeState ? state.url : '';
                return BrowserAddressField(
                  menu: true,
                  initialText: (page?.uri.isNotEmpty ?? false)
                      ? page!.uri
                      : url,
                  onSubmitted: (text) => browserGo(ref, windowId, text),
                  onCancel: hide,
                );
              },
            ),
          ),
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}
