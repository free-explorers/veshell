import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_window_map.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/shared/mpris/model/mpris_player.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';

part 'private_windows.g.dart';

/// The windows of private tiles, their dialogs included.
@riverpod
ISet<MetaWindowId> privateWindows(Ref ref) => {
  for (final MapEntry(key: metaWindowId, value: windowId)
      in ref.watch(metaWindowWindowMapProvider).entries)
    if (_isPrivate(ref, windowId)) metaWindowId,
}.lock;

bool _isPrivate(Ref ref, WindowId? windowId) {
  try {
    return switch (windowId) {
      ApplicationTileId() => ref.watch(
        applicationTileStateProvider(windowId).select((tile) => tile.private),
      ),
      DialogWindowId() => _isPrivate(
        ref,
        ref.watch(
          dialogWindowStateProvider(
            windowId,
          ).select((dialog) => dialog.parentWindowId),
        ),
      ),
      EphemeralWindowId() || null => false,
    };
  } on Object {
    // A window that is going: its tile is gone already.
    return false;
  }
}

/// The applications of private tiles, by id.
@riverpod
ISet<String> privateApplications(Ref ref) => {
  for (final tileId
      in ref
          .watch(windowManagerProvider.select((state) => state.windows))
          .whereType<ApplicationTileId>())
    ?ref.watch(
      applicationTileStateProvider(tileId).select(
        (tile) =>
            tile.private && tile.client != null ? tile.properties.appId : null,
      ),
    ),
}.lock;

/// Whether [player] plays in a private tile. A client's does not say which
/// window it is about: any private one of its application counts.
bool isPrivatePlayer(WidgetRef ref, MprisPlayer player) {
  if (nativeTileOfPlayer(ref, player) case final tile?) {
    return ref.watch(
      applicationTileStateProvider(tile).select((tile) => tile.private),
    );
  }
  final applications = ref.watch(privateApplicationsProvider);
  if (applications.isEmpty) {
    return false;
  }
  final id = player.iconId;
  final entry = ref.watch(localizedDesktopEntryForIdProvider(id)).value;
  return applications.contains(id) ||
      applications.contains(entry?.desktopEntry.id);
}
