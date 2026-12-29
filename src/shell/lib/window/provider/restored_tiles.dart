import 'dart:convert';

import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// Whether tile [windowId] of the last session comes back: its state is still
/// in [storage], and it was persistent.
///
/// Read from the storage rather than from the tile: the windows and the
/// workspaces are restored in no set order, and must agree.
bool isTileRestored(PersistentStorage storage, ApplicationTileId windowId) {
  final data = storage.read(applicationTileStorageKey(windowId))?.data;
  if (data == null) {
    return false;
  }
  return switch (jsonDecode(data)) {
    {'persistent': false} => false,
    _ => true,
  };
}
