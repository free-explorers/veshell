import 'dart:async';

import 'package:arena_listener/arena_listener.dart';
import 'package:defer_pointer/defer_pointer.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/widget/files_client_drop.dart';
import 'package:shell/meta_window/provider/meta_window_id_per_surface_id.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/monitor/provider/monitor_by_name.dart';
import 'package:shell/monitor/widget/current_screen_id.dart';
import 'package:shell/platform/model/event/meta_window_patches/meta_window_patches.serializable.dart';
import 'package:shell/platform/model/request/mouse_buttons_event/mouse_buttons_event.serializable.dart';
import 'package:shell/platform/model/request/touch/touch.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/pointer/model/pointer_focus.serializable.dart';
import 'package:shell/pointer/provider/pointer_focus.manager.dart';
import 'package:shell/shared/provider/mouse_button_tracker.dart';
import 'package:shell/tile_grab/widget/tile_grab_region.dart';
import 'package:shell/wayland/model/wl_surface.dart';
import 'package:shell/wayland/provider/wl_surface_state.dart';
import 'package:shell/wayland/widget/surface/surface_origin_scope.dart';

/// Handles all input events for a given window or popup, and redirects them to the platform which will then be
/// forwarded to the appropriate surface.
class ViewInputListener extends HookConsumerWidget {
  const ViewInputListener({
    required this.surfaceId,
    required this.surfaceSize,
    required this.child,
    this.globalOffsetOverride,
    super.key,
  });

  final SurfaceId surfaceId;

  /// The surface's logical size. The input region is clipped to it: without a
  /// client-set region the compositor reports the whole buffer, whose size is
  /// in buffer pixels, so on a scaled output it reached past the surface and
  /// took clicks meant for whatever is beside it.
  final Size surfaceSize;
  final Widget child;

  /// Surface-buffer origin in compositor-global logical coordinates, when the
  /// floating placement is authoritative.
  ///
  /// A floating X11 window can move itself (`configure_request`) or be moved by
  /// the compositor. Deriving the pointer basis from the Flutter render box in
  /// that case feeds the rendered position back into the client's own drag and
  /// makes it accelerate. A floating Wayland client has no native move, but
  /// its CSD shadow margin makes the box origin differ from the surface-buffer
  /// origin, so the floating stack passes the latter here for both backends.
  /// Tiled windows leave this `null` and keep the render-box basis.
  final Offset? globalOffsetOverride;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pointerFocusManager = ref.read(pointerFocusManagerProvider.notifier);

    final inputRegion = ref.watch(
      wlSurfaceStateProvider(surfaceId).select((v) => v.inputRegion),
    );

    // `localToGlobal` is relative to this monitor's Flutter view, but the
    // compositor expects the surface origin in global compositor space to
    // derive surface-relative pointer coordinates. On a monitor whose
    // compositor origin is not (0, 0), omitting this offset makes the pointer
    // land far outside the surface, so hover and clicks never reach it.
    final monitorName = CurrentMonitorName.of(context);
    final monitorLocation =
        ref.watch(monitorByNameProvider(monitorName))?.location ?? Offset.zero;

    final reportsOrigin = SurfaceOriginScope.reportsOf(context);

    final globalKey = useMemoized(GlobalKey.new);
    final isHovered = useRef(false);
    // Presses that start a tile grab belong to the shell: the client never
    // sees them, nor the release the arena loss would otherwise report.
    final grabPointers = useRef(<int>{});
    final lastReportedOffset = useRef<Offset?>(null);

    // Surface origin in global compositor space: its view-local render
    // position plus the monitor's compositor origin.
    Offset globalOffsetForSurface() {
      final override = globalOffsetOverride;
      if (override != null) {
        return override;
      }
      final renderBox =
          globalKey.currentContext?.findRenderObject() as RenderBox?;
      return (renderBox?.localToGlobal(Offset.zero) ?? Offset.zero) +
          monitorLocation;
    }

    // A popup can move under a stationary cursor (X11 menus/toolbars). Hover
    // events do not fire for that move, so push the new render origin after the
    // layout that actually moved the widget. This keeps the client's hover
    // coordinates in step with the pixels it is highlighting.
    useEffect(() {
      if (!reportsOrigin) {
        return null;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) {
          return;
        }
        final offset = globalOffsetForSurface();
        // An ancestor that does not paint this surface zeroes its paint
        // transform, so `localToGlobal` is NaN: a workspace page kept alive
        // off screen, or a FittedBox of empty size. There is no on-screen
        // origin to report, and the compositor's integer offset cannot carry
        // NaN; the next build once the surface is painted again publishes it.
        if (!offset.isFinite) {
          return;
        }
        // Keep the focus master's surface-origin registry current. Popup
        // teardown uses it to restore the owner's render-space focus, not the
        // synthetic X11 root position.
        ref.read(surfaceRenderOriginsProvider.notifier).set(surfaceId, offset);
        // Rust derives popup origins from the parent render origin. Rendered
        // positions are authoritative for tiled windows whose native X11
        // position is synthetic.
        final metaWindowId = ref.read(
          metaWindowIdPerSurfaceIdProvider(surfaceId),
        );
        if (metaWindowId != null) {
          try {
            final metaWindow = ref.read(metaWindowStateProvider(metaWindowId));
            if (metaWindow.renderOrigin != offset) {
              unawaited(
                ref
                    .read(metaWindowStateProvider(metaWindowId).notifier)
                    .patch(
                      MetaWindowPatchMessage.updateRenderOrigin(
                        id: metaWindowId,
                        value: offset,
                      ),
                    ),
              );
            }
          } on Object {
            // The MetaWindow can be torn down between the mapping lookup and
            // this post-frame callback.
          }
        }
        if (!isHovered.value || lastReportedOffset.value == offset) {
          return;
        }
        lastReportedOffset.value = offset;
        _pointerMoved(ref, offset);
      });
      return null;
    });

    return DeferPointer(
      // Inside the deferred subtree: the hit test of a drag reaches the
      // surface from the handler, past anything wrapped around this one.
      child: FilesClientDropTarget(
        child: Stack(
          key: globalKey,
          clipBehavior: Clip.none,
          children: [
            IgnorePointer(child: child),
            Positioned.fromRect(
              rect: _clipToSurface(inputRegion, surfaceSize),
              child: ArenaListener(
                onPointerDown: (event) {
                  // The client has the touch: no drag or tap of the shell
                  // around it may take it too.
                  if (event.kind == PointerDeviceKind.touch) {
                    return GestureDisposition.accepted;
                  }
                  if (TileGrabRegion.claims(context, event)) {
                    grabPointers.value.add(event.pointer);
                    return null;
                  }
                  _onPointerDown(ref, event, globalOffsetForSurface());
                  return null;
                },
                onPointerMove: (event, disposition) {
                  if (disposition == GestureDisposition.rejected) {
                    return;
                  }
                  _onPointerMove(ref, event, globalOffsetForSurface());
                  return null;
                },
                onPointerUp: (event, disposition) {
                  if (disposition == GestureDisposition.rejected) {
                    return null;
                  }
                  _onPointerUp(ref, event);
                  return GestureDisposition.accepted;
                },
                onPointerCancel: (_, _) {
                  return GestureDisposition.rejected;
                },
                // The grab wins the arena, so every later event of its pointer
                // arrives rejected and is ignored above.
                onLose: (event) {
                  if (grabPointers.value.remove(event.pointer)) return;
                  unawaited(_onLoseArena(ref, event));
                },
                child: Listener(
                  // Sent from here, the innermost listener, so it precedes the
                  // activation the listeners around send: the compositor must
                  // know the press is on a popup (see `activate_window`).
                  onPointerDown: (event) {
                    if (event.kind == PointerDeviceKind.touch) {
                      _touchDown(ref, event, globalOffsetForSurface());
                    }
                  },
                  onPointerHover: (event) {
                    if (event.kind == PointerDeviceKind.mouse) {
                      _pointerMoved(ref, globalOffsetForSurface());
                    }
                  },
                  onPointerSignal: (event) {
                    // https://api.flutter.dev/flutter/gestures/PointerSignalResolver-class.html
                    // Don't propagate scroll events to parent widgets.
                    // Just register an empty handler because dispatching of
                    // scroll events is handled by the Wayland server.
                    GestureBinding.instance.pointerSignalResolver.register(
                      event,
                      (event) {},
                    );
                  },
                  child: MouseRegion(
                    onEnter: (_) {
                      isHovered.value = true;
                      final offset = globalOffsetForSurface();
                      lastReportedOffset.value = offset;
                      pointerFocusManager.enterSurface(
                        PointerFocus(
                          surfaceId: surfaceId,
                          globalOffset: offset,
                        ),
                      );
                    },
                    onExit: (_) {
                      isHovered.value = false;
                      lastReportedOffset.value = null;
                      pointerFocusManager.exitSurface(surfaceId);
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _touchDown(WidgetRef ref, PointerDownEvent event, Offset globalOffset) {
    // A surface that is not painted has no on-screen origin.
    if (!globalOffset.isFinite) return;
    unawaited(
      ref
          .read(platformManagerProvider.notifier)
          .request(
            TouchDownRequest(
              message: TouchDownMessage(
                surfaceId: surfaceId,
                touchId: event.device,
                globalOffset: globalOffset,
              ),
            ),
          ),
    );
  }

  Future<void> _onPointerDown(
    WidgetRef ref,
    PointerEvent event,
    Offset globalOffset,
  ) async {
    if (event.kind == PointerDeviceKind.mouse) {
      // A popup can move under a stationary cursor (X11 menus and toolbars
      // reposition themselves). Refresh the render origin before the click so
      // the button press uses the current visible surface, not the hover
      // offset from before the move.
      _pointerMoved(ref, globalOffset);
      final pointerFocusManager = ref.read(
        pointerFocusManagerProvider.notifier,
      );
      // Serialized, so a release arriving while the press still waits on the
      // pointer focus goes out after it (see `MouseButtonTracker`).
      await ref.read(mouseButtonTrackerProvider).serialize(() async {
        await pointerFocusManager.flushFocus();
        await _mouseButtonsChanged(ref, event.buttons);
        pointerFocusManager.startPotentialDrag();
      });
    }
  }

  Future<void> _onPointerMove(
    WidgetRef ref,
    PointerEvent event,
    Offset globalOffset,
  ) async {
    if (event.kind == PointerDeviceKind.mouse) {
      // If a button is being pressed while another one is already down,
      // it's considered a move event, not a down event.
      _pointerMoved(ref, globalOffset);
      await _sendMouseButtonsToPlatform(ref, event.buttons);
    }
  }

  Future<void> _onPointerUp(WidgetRef ref, PointerUpEvent event) async {
    if (event.kind == PointerDeviceKind.mouse) {
      final pointerFocusManager = ref.read(
        pointerFocusManagerProvider.notifier,
      );
      await ref.read(mouseButtonTrackerProvider).serialize(() async {
        await _mouseButtonsChanged(ref, event.buttons);
        pointerFocusManager.stopPotentialDrag();
      });
    }
  }

  Future<void> _onLoseArena(
    WidgetRef ref,
    PointerEvent lastPointerEvent,
  ) async {
    if (lastPointerEvent.kind == PointerDeviceKind.mouse) {
      final pointerFocusManager = ref.read(
        pointerFocusManagerProvider.notifier,
      );
      await ref.read(mouseButtonTrackerProvider).serialize(() async {
        await _mouseButtonsChanged(ref, 0);
        pointerFocusManager.stopPotentialDrag();
      });
    }
  }

  /// Forwards the change of pressed buttons, after any forwarding still in
  /// flight.
  Future<void> _sendMouseButtonsToPlatform(WidgetRef ref, int buttons) {
    return ref
        .read(mouseButtonTrackerProvider)
        .serialize(() => _mouseButtonsChanged(ref, buttons));
  }

  /// Forwards the change of pressed buttons. Only call it from a
  /// [MouseButtonTracker.serialize] task.
  Future<void> _mouseButtonsChanged(WidgetRef ref, int buttons) async {
    final events = ref
        .read(mouseButtonTrackerProvider)
        .trackButtonState(buttons);

    if (events.isNotEmpty) {
      await _mouseButtonsEvent(ref, events);
    }
  }

  Future<void> _mouseButtonsEvent(
    WidgetRef ref,
    List<MouseButtonEvent> events,
  ) {
    return ref
        .read(platformManagerProvider.notifier)
        .request(
          MouseButtonsEventRequest(
            message: MouseButtonsEventMessage(
              surfaceId: surfaceId,
              buttons: events
                  .map(
                    (e) => Button(
                      button: e.button,
                      isPressed: e.state == MouseButtonState.pressed,
                    ),
                  )
                  .toList()
                  .lockUnsafe,
            ),
          ),
        );
  }

  static Rect _clipToSurface(Rect inputRegion, Size surfaceSize) {
    final clipped = inputRegion.intersect(Offset.zero & surfaceSize);
    return clipped.isEmpty ? Rect.zero : clipped;
  }

  void _pointerMoved(WidgetRef ref, Offset globalOffset) {
    return ref
        .read(pointerFocusManagerProvider.notifier)
        .hoverSurface(
          PointerFocus(surfaceId: surfaceId, globalOffset: globalOffset),
        );
  }
}
