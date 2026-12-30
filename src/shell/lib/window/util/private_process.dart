import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

extension PrivateProcess on Ref {
  /// Whether process [pid] shows a window in a private tile among [windows].
  bool runsPrivateTile(Iterable<WindowId> windows, int? pid) =>
      pid != null &&
      windows.whereType<ApplicationTileId>().map(readApplicationTile).any((
        tile,
      ) {
        return tile.private &&
            tile.metaWindowId != null &&
            tile.properties.pid == pid;
      });
}
