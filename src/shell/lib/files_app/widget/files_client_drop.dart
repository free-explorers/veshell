import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/files_app/widget/files_drag.dart';
import 'package:shell/platform/provider/platform_manager.dart';

/// Lets a drag of entries out of Files drop into a client's surface
/// ([child]): over it, the compositor carries the drag into the client as a
/// Wayland drag and drop, which the release drops.
///
/// Surfaces nest (subsurfaces, popups over their window), so the drag is
/// handed to the compositor once while it is over any of them, and taken
/// back when it has left them all.
class FilesClientDropTarget extends ConsumerWidget {
  const FilesClientDropTarget({required this.child, super.key});

  final Widget child;

  /// The surfaces the drag is over.
  static int _entered = 0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    PlatformManager platform() => ref.read(platformManagerProvider.notifier);
    return DragTarget<FilesDragData>(
      onWillAcceptWithDetails: (details) {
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
      onLeave: (_) {
        if (_entered > 0 && --_entered == 0) {
          unawaited(platform().cancelFilesDrag());
        }
      },
      onAcceptWithDetails: (_) {
        if (_entered > 0) {
          _entered = 0;
          unawaited(platform().dropFilesDrag());
        }
      },
      builder: (context, _, _) => child,
    );
  }
}
