import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/widget/files_drag.dart';
import 'package:shell/platform/provider/platform_manager.dart';

/// Lets a drag of entries out of Files drop into a client's surface
/// ([child]): over it, the compositor carries the drag into the client as a
/// Wayland drag and drop, which the release drops.
///
/// Surfaces nest (subsurfaces, popups over their window), so the drag is
/// handed to the compositor once while it is over any of them, and taken
/// back when it has left them all.
class FilesClientDropTarget extends HookWidget {
  const FilesClientDropTarget({required this.child, super.key});

  final Widget child;

  /// The surfaces the drag is over.
  static int _entered = 0;

  @override
  Widget build(BuildContext context) {
    // The container, not the widget's ref: the leave below may run as the
    // widget goes away.
    final container = ProviderScope.containerOf(context, listen: false);
    PlatformManager platform() =>
        container.read(platformManagerProvider.notifier);
    // Whether the drag is over this surface.
    final hovered = useRef(false);

    void leave() {
      if (!hovered.value) {
        return;
      }
      hovered.value = false;
      if (_entered > 0 && --_entered == 0) {
        unawaited(platform().cancelFilesDrag());
      }
    }

    // A surface that goes away under the drag is never told it left: it
    // leaves as it goes, or the compositor would keep the pointer grabbed.
    useEffect(() => leave, const []);

    return DragTarget<FilesDragData>(
      onWillAcceptWithDetails: (details) {
        if (hovered.value) {
          return true;
        }
        hovered.value = true;
        if (_entered++ == 0) {
          final paths = details.data.paths;
          unawaited(
            platform().startFilesDrag(
              uris: [for (final path in paths) Uri.file(path).toString()],
              paths: paths,
            ),
          );
        }
        return true;
      },
      onLeave: (_) => leave(),
      onAcceptWithDetails: (_) {
        hovered.value = false;
        if (_entered > 0) {
          _entered = 0;
          unawaited(platform().dropFilesDrag());
        }
      },
      builder: (context, _, _) => child,
    );
  }
}
