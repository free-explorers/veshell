import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';

part 'immersive_windows.g.dart';

/// The windows shown out of their tile, over their whole monitor (see
/// `useImmersiveFullscreen`).
///
/// The monitor sizes them and shows their popups meanwhile; their tile does
/// neither.
@Riverpod(keepAlive: true)
class ImmersiveWindows extends _$ImmersiveWindows {
  @override
  Set<MetaWindowId> build() => const {};

  void add(MetaWindowId metaWindowId) {
    if (!state.contains(metaWindowId)) {
      state = {...state, metaWindowId};
    }
  }

  void remove(MetaWindowId metaWindowId) {
    // The tile can outlive the shell's state by a frame as it shuts down.
    if (ref.mounted && state.contains(metaWindowId)) {
      state = {...state}..remove(metaWindowId);
    }
  }
}
