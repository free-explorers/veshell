import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/capture/widget/hidden_from_captures.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/wayland/provider/wl_surface_state.dart';
import 'package:shell/wayland/widget/surface_visibility.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/widget/window_placeholder.dart';

/// The content of a [ApplicationTile] tile as it is shown in its slot: the
/// placeholder, the window's live buffer, or an open native application.
///
/// A copy for display only: the placeholder must neither take focus nor
/// launch, and a live window is drawn from its texture so a second
/// `MetaSurfaceWidget` does not report input and render origins for the same
/// surface.
class TileFace extends ConsumerWidget {
  const TileFace({
    required this.window,
    required this.layoutSize,
    required this.windowSize,
    this.focused = false,
    this.elevation = 0,
    this.radius = 0,
    this.showsCard = true,
    super.key,
  });

  final ApplicationTile window;

  /// The size the content is laid out at, before it is fitted to the slot.
  final Size layoutSize;

  /// The size a displayed window is laid out at, anchored top-left, like a
  /// tile shows it until the client resizes to its new slot.
  final Size windowSize;

  /// Draws the focused placeholder look regardless of the real focus.
  final bool focused;

  /// Whether the placeholder has its card, which offers to start the
  /// application: not for a tile that goes with it.
  final bool showsCard;

  final double elevation;
  final double radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final placeholder = ExcludeFocus(
      child: WindowPlaceholder(
        isSelected: true,
        window: window,
        displayFocused: focused,
        part: showsCard ? null : PlaceholderPart.background,
      ),
    );
    final metaWindowId = window.metaWindowId;
    final face = Material(
      elevation: elevation,
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      // The rect and the layout size reshape together, so filling distorts
      // by a fraction of a pixel at most.
      child: FittedBox(
        fit: BoxFit.fill,
        child: SizedBox.fromSize(
          size: layoutSize,
          child: metaWindowId == null
              ? switch (window.source) {
                  NativeSource(state: final nativeState, isOpen: true) =>
                    OverflowBox(
                      alignment: Alignment.topLeft,
                      minWidth: windowSize.width,
                      maxWidth: windowSize.width,
                      minHeight: windowSize.height,
                      maxHeight: windowSize.height,
                      child: _LiveNativeApp(
                        windowId: window.windowId,
                        nativeState: nativeState,
                      ),
                    ),
                  _ => placeholder,
                }
              : OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: windowSize.width,
                  maxWidth: windowSize.width,
                  minHeight: windowSize.height,
                  maxHeight: windowSize.height,
                  child: _LiveWindow(
                    metaWindowId: metaWindowId,
                    fallback: placeholder,
                  ),
                ),
        ),
      ),
    );
    return HiddenFromCaptures(hidden: window.private, child: face);
  }
}

/// An open native application, drawn again from its state: it has no buffer
/// to copy. A copy for display only: it never takes focus.
class _LiveNativeApp extends HookWidget {
  const _LiveNativeApp({required this.windowId, required this.nativeState});

  final ApplicationTileId windowId;
  final NativeState nativeState;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    // Not under a disabled TickerMode: Riverpod pauses the providers there,
    // and the application would wait for its content for ever.
    child: nativeApplicationOf(nativeState).buildContent(
      NativeTile(
        windowId: windowId,
        // Its own node: the tile's is attached to the live application.
        focusNode: useFocusNode(skipTraversal: true),
        isMirror: true,
      ),
      nativeState,
    ),
  );
}

/// The window's current buffer, fitted into the tile. Only the texture is
/// drawn: a second `SurfaceWidget` would also report input and render origins
/// for the surface and confuse the compositor.
class _LiveWindow extends ConsumerWidget {
  const _LiveWindow({required this.metaWindowId, required this.fallback});

  final MetaWindowId metaWindowId;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A tile can briefly outlive its window; see `WindowWidget`.
    int? surfaceId;
    try {
      surfaceId = ref.watch(
        metaWindowStateProvider(metaWindowId).select((w) => w.surfaceId),
      );
    } on Object {
      surfaceId = null;
    }
    final texture = surfaceId == null
        ? null
        : ref.watch(wlSurfaceStateProvider(surfaceId).select((s) => s.texture));
    if (texture == null || texture.size.isEmpty) return fallback;
    return FittedBox(
      child: SizedBox.fromSize(
        size: texture.size,
        child: SurfaceVisibilityProbe(
          surfaceId: surfaceId!,
          child: Texture(textureId: texture.id),
        ),
      ),
    );
  }
}
