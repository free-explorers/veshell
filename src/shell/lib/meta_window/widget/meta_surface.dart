import 'package:defer_pointer/defer_pointer.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/capture/widget/hidden_from_captures.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/meta_window/provider/meta_window_window_map.dart';
import 'package:shell/meta_window/widget/meta_surface_decoration.dart';
import 'package:shell/monitor/widget/current_screen_id.dart';
import 'package:shell/platform/model/event/meta_window_patches/meta_window_patches.serializable.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/wayland/model/wl_surface.dart';
import 'package:shell/wayland/provider/wl_surface_state.dart';
import 'package:shell/wayland/widget/surface.dart';
import 'package:shell/wayland/widget/surface/pointer_listener.dart';
import 'package:shell/wayland/widget/surface/surface_focus.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/ephemeral_window_state.dart';
import 'package:shell/window/provider/window_manager/title_reassociation.dart';

class MetaSurfaceWidget extends HookConsumerWidget {
  const MetaSurfaceWidget({
    required this.metaWindowId,
    required this.decorated,
    this.focusNode,
    this.onTitleBarMoveStart,
    super.key,
  });
  final MetaWindowId metaWindowId;
  final FocusNode? focusNode;
  final bool decorated;

  /// Invoked when the shell-drawn title bar receives a primary-button press.
  ///
  /// The floating tile provides a callback that asks the compositor to start a
  /// native move; the dialog area leaves it `null` and keeps the historical
  /// local drag.
  final VoidCallback? onTitleBarMoveStart;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metaWindow = ref.watch(metaWindowStateProvider(metaWindowId));

    final surfaceId = ref.watch(
      metaWindowStateProvider(metaWindowId).select((value) => value.surfaceId),
    );
    final offset = Offset(
      -1 * (metaWindow.geometry?.left ?? 0),
      -1 * (metaWindow.geometry?.top ?? 0),
    );

    final currentMonitor = CurrentMonitorName.of(context);
    geometryLog.fine(
      'window layout id=$metaWindowId surface=$surfaceId '
      'geometry=${metaWindow.geometry} offset=$offset '
      'scale=${metaWindow.scaleRatio} monitor=$currentMonitor',
    );

    // Measure the sizing contract: the shell patches `geometry` to the tile
    // bounds in maximized/fullscreen mode and the client is expected to commit
    // a buffer of the same logical size. A client that ignores the configure
    // (e.g. a fixed-size window) leaves the committed texture at its own size,
    // which shows up here as `match=false`. Logged only when the measured
    // tuple changes so a repainting client does not flood the log.
    final (committedSurfaceSize, bufferScale, viewportSize) = ref.watch(
      wlSurfaceStateProvider(
        surfaceId,
      ).select((v) => (v.texture?.size, v.scale, v.viewportSize)),
    );
    final targetSize = metaWindow.geometry?.size;
    final logicalSize = committedSurfaceSize == null
        ? null
        : surfaceLogicalSize(
            committedSurfaceSize,
            bufferScale,
            metaWindow.scaleRatio,
            viewportSize: viewportSize,
          );
    final lastSizingSignature = useRef<String?>(null);
    final sizingSignature =
        '$targetSize|$logicalSize|'
        '${metaWindow.isFixedSized}|${metaWindow.scaleRatio}';
    useEffect(() {
      if (lastSizingSignature.value == sizingSignature) {
        return null;
      }
      lastSizingSignature.value = sizingSignature;
      final matches =
          targetSize != null &&
          logicalSize != null &&
          (targetSize.width - logicalSize.width).abs() < 1 &&
          (targetSize.height - logicalSize.height).abs() < 1;
      geometryLog.info(
        'sizing surface id=$metaWindowId surface=$surfaceId '
        'target=$targetSize actual=$logicalSize '
        'fixed=${metaWindow.isFixedSized} '
        'scale=${metaWindow.scaleRatio} match=$matches',
      );
      return null;
    }, [sizingSignature]);
    useEffect(() {
      if (ref.read(metaWindowStateProvider(metaWindowId)).currentOutput !=
          currentMonitor) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          ref
              .read(metaWindowStateProvider(metaWindowId).notifier)
              .patch(
                MetaWindowPatchMessage.updateCurrentOutput(
                  id: metaWindowId,
                  value: currentMonitor,
                ),
              );
        });
      }
      return null;
    }, [currentMonitor]);
    // Input means the user is working in this window: a restored window's late
    // title must not move it to another tile from under them. Input to a
    // dialog counts for the window its tile displays, too.
    void endProvisionalOwnership() {
      final reassociation = ref.read(titleReassociationProvider.notifier)
        ..markInteracted(metaWindowId);
      final owner = ref.read(metaWindowWindowMapProvider).get(metaWindowId);
      if (owner is! DialogWindowId) {
        return;
      }
      final parent = ref.read(dialogWindowStateProvider(owner)).parentWindowId;
      final displayed = switch (parent) {
        ApplicationTileId() =>
          ref.read(applicationTileStateProvider(parent)).metaWindowId,
        EphemeralWindowId() =>
          ref.read(ephemeralWindowStateProvider(parent)).metaWindowId,
        DialogWindowId() => null,
      };
      if (displayed != null) {
        reassociation.markInteracted(displayed);
      }
    }

    return Center(
      child: SurfaceFocus(
        focusNode: focusNode,
        onClientKey: endProvisionalOwnership,
        child: Listener(
          onPointerDown: (_) => endProvisionalOwnership(),
          child: ActivateSurfaceOnPointerDown(
            surfaceId: surfaceId,
            // Be sure to not put pointer listener behind the DeferredPointerHandler
            // Since Hit detection between DeferPointer and the handler are bypassed
            child: DeferredPointerHandler(
              child: Stack(
                clipBehavior: Clip.none,
                alignment: AlignmentDirectional.center,
                children: [
                  Positioned(
                    left: offset.dx,
                    top: offset.dy,
                    child: PrivateWindowArea(
                      metaWindowId: metaWindowId,
                      child: MetaSurfaceDecoration(
                        metaWindowId: metaWindowId,
                        enabled: decorated,
                        onTitleBarMoveStart: onTitleBarMoveStart,
                        child: SurfaceWidget(
                          surfaceId: surfaceId,
                          scaleRatio: metaWindow.scaleRatio,
                          // A floating window's surface origin is the
                          // authoritative pointer basis. X11 clients can move
                          // themselves (Zoom's panels) and the compositor can move
                          // them; deriving the basis from the lagging render box
                          // feeds that lag back into the client's drag. Wayland
                          // clients subtract their CSD geometry margin so the
                          // basis is the surface buffer, not the window box.
                          globalOffsetOverride:
                              metaWindow.floatingSurfaceOrigin,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
