import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/screen/util/keyboard_hold.dart';
import 'package:shell/settings/provider/state/focus_follows_mouse_setting.dart';

/// Calls [onFocus] when the pointer crosses into [child], while the focus
/// follows the pointer (see [focusFollowsMouseSettingProvider]).
///
/// On each motion, what lies where the pointer was is compared with what lies
/// where it is now, both in the current layout, as Niri does. Only the pointer
/// crossing an edge counts: whatever slides under it changes nothing until it
/// does, and neither does motion within [child].
///
/// While the focus is held (a button, an open menu, a prompt), where the
/// pointer was stays where it was when that began: what it crossed into counts
/// on the first motion afterwards.
class FocusFollowsMouse extends HookConsumerWidget {
  const FocusFollowsMouse({
    required this.onFocus,
    required this.child,
    super.key,
  });

  final VoidCallback onFocus;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    _usePointerTrail(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      // Hovering is moving without a button held.
      onPointerHover: (event) {
        if (ref.read(focusFollowsMouseSettingProvider) &&
            _PointerTrail.instance.enteredRegion(context, event) &&
            !_PointerTrail.instance.isHeld) {
          onFocus();
        }
      },
      child: child,
    );
  }
}

/// Follows the pointer across the [FollowedTile]s of [child].
///
/// The tiles are found by where they are, rather than by what gets the
/// pointer: a row takes no pointer while it scrolls, and the crossings made
/// meanwhile count all the same.
class TilesFollowMouse extends HookConsumerWidget {
  const TilesFollowMouse({required this.child, super.key});

  final Widget child;

  /// Drops the crossings not followed yet: a tile was chosen otherwise, and
  /// keeps the keyboard until the pointer crosses again.
  static void settle() => _PointerTrail.instance.settleTiles();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    _usePointerTrail(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerHover: (event) {
        if (ref.read(focusFollowsMouseSettingProvider)) {
          _PointerTrail.instance.enteredTile(event)?.onFocus();
        }
      },
      child: child,
    );
  }
}

/// A tile [TilesFollowMouse] gives the keyboard to, calling [onFocus].
class FollowedTile extends HookWidget {
  const FollowedTile({
    required this.enabled,
    required this.onFocus,
    required this.child,
    super.key,
  });

  /// Whether the tile can be followed into (its workspace is the selected
  /// one, not one sliding out).
  final bool enabled;
  final VoidCallback onFocus;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tile = useMemoized(() => _Tile(context), [context]);
    tile
      ..enabled = enabled
      ..onFocus = onFocus;
    useEffect(() {
      _tiles.add(tile);
      return () => _tiles.remove(tile);
    }, [tile]);
    return child;
  }
}

/// Covers the tiles of a screen: what the pointer crosses over [child] counts
/// on its first motion over the tiles again.
class CoversFollowedTiles extends StatelessWidget {
  const CoversFollowedTiles({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerHover: (event) => _PointerTrail.instance.coverTiles(event),
    child: child,
  );
}

final _tiles = <_Tile>{};

class _Tile {
  _Tile(this._context);

  final BuildContext _context;
  bool enabled = false;
  VoidCallback onFocus = () {};

  bool contains(_Place place) {
    if (!enabled || !_context.mounted) {
      return false;
    }
    final box = _context.findRenderObject();
    if (View.maybeOf(_context)?.viewId != place.viewId || box is! RenderBox) {
      return false;
    }
    // The row clips the tiles out of view, which reach under what is next to
    // it.
    final row = RenderAbstractViewport.maybeOf(box);
    return _boxContains(box, place.position) &&
        (row is! RenderBox || _boxContains(row as RenderBox, place.position));
  }
}

bool _boxContains(RenderBox box, Offset position) =>
    box.attached &&
    box.hasSize &&
    // NaN, so nowhere, when an ancestor does not paint the box.
    (box.localToGlobal(Offset.zero) & box.size).contains(position);

typedef _Place = ({int viewId, Offset position});

void _usePointerTrail(BuildContext context) {
  final container = ProviderScope.containerOf(context, listen: false);
  useEffect(() {
    _PointerTrail.instance.attach(container);
    return _PointerTrail.instance.detach;
  }, [container]);
}

/// Where the pointer was when the focus last could follow it.
///
/// Shared by every pointing device: each is a pointer of its own to Flutter,
/// but they move the same cursor.
class _PointerTrail {
  _PointerTrail._();

  static final instance = _PointerTrail._();

  int _users = 0;
  ProviderContainer? _container;

  /// Where the pointer is, and where it was for the regions and the tiles.
  _Place? _now;
  _Place? _lastForRegions;
  _Place? _lastForTiles;

  /// The motion seen over something covering the tiles.
  PointerEvent? _coveredEvent;

  /// The regions lying where the pointer was before [_hitEvent].
  PointerEvent? _hitEvent;
  Set<Object> _hitTargets = const {};

  bool get isHeld {
    final container = _container;
    return container != null && keyboardIsHeld(container);
  }

  void attach(ProviderContainer container) {
    _container = container;
    if (_users++ == 0) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_record);
    }
  }

  void detach() {
    if (--_users == 0) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_record);
      _container = null;
      _now = _lastForRegions = _lastForTiles = null;
      _coveredEvent = _hitEvent = null;
      _hitTargets = const {};
    }
  }

  void coverTiles(PointerEvent event) =>
      _coveredEvent = event.original ?? event;

  void settleTiles() => _lastForTiles = _now;

  /// Whether the motion of [event], which is over [context]'s render object,
  /// came from outside it.
  bool enteredRegion(BuildContext context, PointerEvent event) {
    final last = _lastForRegions;
    if (last == null) {
      return false;
    }
    final original = event.original ?? event;
    if (!identical(_hitEvent, original)) {
      final result = HitTestResult();
      RendererBinding.instance.hitTestInView(
        result,
        last.position,
        last.viewId,
      );
      _hitEvent = original;
      _hitTargets = {for (final entry in result.path) entry.target};
    }
    return !_hitTargets.contains(context.findRenderObject());
  }

  /// The tile the motion of [event] crossed into, if it did.
  _Tile? enteredTile(PointerEvent event) {
    final last = _lastForTiles;
    if (last == null || identical(_coveredEvent, event.original ?? event)) {
      return null;
    }
    final place = (viewId: event.viewId, position: event.position);
    for (final tile in _tiles) {
      if (tile.contains(place)) {
        return tile.contains(last) || isHeld ? null : tile;
      }
    }
    return null;
  }

  /// Global routes run after the widgets under the pointer got the event.
  void _record(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse &&
        event.kind != PointerDeviceKind.stylus) {
      return;
    }
    // A device appearing has not moved the pointer.
    if (event is! PointerHoverEvent &&
        event is! PointerMoveEvent &&
        event is! PointerDownEvent &&
        event is! PointerUpEvent) {
      return;
    }
    final place = (viewId: event.viewId, position: event.position);
    _now = place;
    final container = _container;
    if (event is! PointerHoverEvent ||
        container == null ||
        (container.read(focusFollowsMouseSettingProvider) && isHeld)) {
      return;
    }
    _lastForRegions = place;
    if (!identical(_coveredEvent, event)) {
      _lastForTiles = place;
    }
  }
}
