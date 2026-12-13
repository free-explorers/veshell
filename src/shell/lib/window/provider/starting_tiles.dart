import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/window/model/window_id.serializable.dart';

part 'starting_tiles.g.dart';

/// The tiles the tiled launcher started, and whether their launch has begun:
/// each shows its launch full tile, as an ephemeral window does, until its
/// window shows or the user dismisses a failed launch.
///
/// The launcher requests the launch as it creates a tile, before the tile's
/// placeholder begins it: the tile shows it starting from its first frame,
/// which is what the launch morph grows into. A Start or Resume from a tile's
/// card is not one of these: it keeps the card.
@Riverpod(keepAlive: true)
class StartingTiles extends _$StartingTiles {
  @override
  IMap<PersistentWindowId, bool> build() => const IMapConst({});

  /// [windowId]'s application is to start as soon as its tile is shown.
  void request(PersistentWindowId windowId) {
    state = state.add(windowId, false);
  }

  /// Whether the caller is the one to begin [windowId]'s requested launch:
  /// only the first claim is, so a placeholder built again never begins it
  /// twice.
  bool claim(PersistentWindowId windowId) {
    if (state[windowId] != false) {
      return false;
    }
    state = state.add(windowId, true);
    return true;
  }

  /// [windowId] no longer shows its application starting.
  void done(PersistentWindowId windowId) {
    if (state.containsKey(windowId)) {
      state = state.remove(windowId);
    }
  }
}
