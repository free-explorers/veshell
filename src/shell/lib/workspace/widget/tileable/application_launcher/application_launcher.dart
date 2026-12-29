import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/starting_tiles.dart';
import 'package:shell/workspace/model/launch_morph_request.dart';
import 'package:shell/workspace/provider/launch_morphs.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/app_drawer/app_drawer.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launch_options_bar.dart';
import 'package:shell/workspace/widget/tileable/tileable.dart';
import 'package:shell/workspace/widget/workspace_focusable.dart';

/// The [Tileable] that launches applications as application tile tiles (see
/// `docs/specifications/application_launcher.md`).
class ApplicationLauncherTileable extends Tileable {
  /// Const constructor
  const ApplicationLauncherTileable({
    required this.workspaceId,
    required this.onSelect,
    required super.isSelected,
    super.key,
  });

  /// The workspace it launches into, whose launch options it shows.
  final WorkspaceId workspaceId;

  /// Creates the tile for the given entry, in the launcher's place; returns
  /// its window.
  final ApplicationTileId Function(LocalizedDesktopEntry entry) onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final focusNode = useFocusScopeNode(
      debugLabel: 'ApplicationLauncherTileable',
    );
    // The search field is the launcher's keyboard. The tile owns its node so it
    // can hand the caret over when it takes the keyboard, the way a window tile
    // owns the node of the window it shows.
    final searchFocusNode = useFocusNode(debugLabel: 'AppDrawerSearch');

    final tileKey = useMemoized(GlobalKey.new);

    // The tile is created at once, in the launcher's place, and opens with
    // the launched item morphing into its placeholder (`LaunchMorph`).
    Future<void> launch(LocalizedDesktopEntry entry, LaunchOrigin? origin) {
      final box = tileKey.currentContext?.findRenderObject();
      final launcherRect =
          origin != null &&
              box is RenderBox &&
              box.hasSize &&
              !MediaQuery.disableAnimationsOf(context)
          ? box.localToGlobal(Offset.zero) & box.size
          : null;

      final windowId = onSelect(entry);
      final nativeApp = nativeApplicationForAppId(entry.desktopEntry.id);
      if (launcherRect != null && origin != null) {
        ref
            .read(launchMorphsProvider.notifier)
            .start(
              windowId,
              LaunchMorphRequest(
                entry: entry,
                origin: origin,
                launcherRect: launcherRect,
                // A tile that starts its application at once shows it
                // starting, whole; a native application's shows it open.
                fillsTile:
                    nativeApp != null ||
                    ref.read(startingTilesProvider).containsKey(windowId),
              ),
            );
      }
      return Future.value();
    }

    // Selecting the tile or the workspace rebuilds this widget, for the focus
    // gates below. The drawer depends on none of it, and rebuilding it
    // rebuilt its whole grid of entries (hundreds of icons) on every
    // workspace switch. It is built once, with a callback that always runs
    // the latest `launch`, so the rebuild stops here.
    final latestLaunch = useRef(launch)..value = launch;
    final drawer = useMemoized(
      () => AppDrawer(
        onSelect: (entry, origin) => latestLaunch.value(entry, origin),
        searchFocusNode: searchFocusNode,
        options: LaunchOptionsBar(workspaceId: workspaceId),
      ),
      [searchFocusNode, workspaceId],
    );

    // The focus gates live on the scope widget below, not on the node: a
    // `FocusScopeNode` reports its `descendantsAreFocusable` as
    // `canRequestFocus && ...`, so writing that value back onto the node
    // latches it to false the first time the tile is deselected and the search
    // field becomes unreachable (see `WorkspaceWidget`).
    // Re-take the keyboard as well when the workspace may hold it again (its
    // monitor or screen got the keyboard back): see `WorkspaceFocusable`.
    final workspaceCanFocus = WorkspaceFocusable.of(context);
    useEffect(() {
      if (isSelected && workspaceCanFocus) {
        focusNode.requestFocus();
        focusLog.info('ApplicationLauncherTileable requesting focus');
      }
      return null;
    }, [isSelected, workspaceCanFocus]);

    return FocusScope(
      node: focusNode,
      // `autofocus` as well as the request above: at mount the request can land
      // before the scope's `canRequestFocus` gate has been written and be
      // dropped, while a pending autofocus is applied at the end of the frame,
      // by which time the gate is set (`WorkspaceWidget` relies on the same
      // pair). It also re-takes the keyboard when the tile is reactivated.
      autofocus: isSelected,
      canRequestFocus: isSelected,
      // An unselected tile must not hold the keyboard, nor let any descendant
      // hold it: deselecting the launcher has to take the caret back out of the
      // search field.
      descendantsAreFocusable: isSelected,
      onFocusChange: (value) {
        if (!value) {
          return;
        }
        // Whenever the tile's scope takes the keyboard, the search field gets
        // it. Asking the scope to autofocus the field — instead of focusing the
        // scope itself — is also what settles the order against the
        // `requestFocus` above: pending autofocuses are applied after the
        // frame's explicit requests, so the field wins. Focusing the scope left
        // the caret on the scope, where typing filtered nothing.
        focusNode.autofocus(searchFocusNode);
      },
      child: ColoredBox(
        key: tileKey,
        color: Theme.of(context).colorScheme.surfaceContainerLowest,
        child: drawer,
      ),
    );
  }

  @override
  Widget buildPanelWidget(BuildContext context, WidgetRef ref) {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 12),
      child: ShellIcon(MdiIcons.plus),
    );
  }

  /// The launcher has no tile actions (a window tile offers its own here).
  @override
  List<Widget> buildMenuChildren(BuildContext context, WidgetRef ref) {
    return const [];
  }
}
