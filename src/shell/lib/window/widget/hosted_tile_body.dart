import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/shortcut_manager/widget/shell_hotkeys_first.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/widget/window.dart';

/// A native application in the dialog area of the tile it is shown over (see
/// `HostedTiles`): what its own tile would show, its content or its window.
class HostedTileBody extends HookConsumerWidget {
  const HostedTileBody({required this.tileId, this.focusNode, super.key});

  final ApplicationTileId tileId;

  /// The application takes the keyboard through it: the host tile, which
  /// gives it, knows when.
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ownFocusNode = useFocusNode(debugLabel: 'HostedTile $tileId');
    final focusNode = this.focusNode ?? ownFocusNode;
    final window = ref.watch(applicationTileStateProvider(tileId));
    final metaWindowId = window.metaWindowId;
    // The area keeps painting what it showed while it fades out, the
    // application taken out to a tile included: that tile now sizes the
    // window, and draws the content.
    final isHosted = ref.watch(hostOfTileProvider(tileId)) != null;
    final NativeSource source;
    switch (window.source) {
      case final NativeSource native:
        source = native;
      case ClientSource():
        return const SizedBox.shrink();
    }
    final app = nativeApplicationOf(source.state);
    final tile = NativeTile(
      windowId: tileId,
      focusNode: focusNode,
      isSelected: true,
      isOpen: source.isOpen,
      hasWindow: metaWindowId != null,
    );
    final overlay = isHosted ? app.overlay(tile, source.state) : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (metaWindowId != null)
          app.wrapWindow(
            tile,
            source.state,
            WindowWidget(
              metaWindowId: metaWindowId,
              focusNode: focusNode,
              sizesSurface: isHosted,
            ),
          )
        else if (isHosted && source.isOpen)
          ShellHotkeysFirst(child: app.buildContent(tile, source.state)),
        if (overlay != null) Positioned(left: 0, top: 0, child: overlay),
      ],
    );
  }
}
