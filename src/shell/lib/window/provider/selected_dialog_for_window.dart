import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/file_chooser/provider/file_chooser_for_window.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/window/model/dialog_area_entry.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/dialog_set_for_window.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';

part 'selected_dialog_for_window.g.dart';

/// Which entry of the dialog area owned by [parentId] is selected.
///
/// Kept per parent window so the selection survives the panel remounting (a
/// tile can be rebuilt while its dialogs stay), and so two tiles with dialogs
/// open track their own selection. `null` means "follow the default": the
/// newest entry, which is what the old floating stack always raised.
@riverpod
class SelectedDialogForWindow extends _$SelectedDialogForWindow {
  @override
  DialogAreaEntry? build(WindowId parentId) => null;

  /// Selects [entry], or `null` to fall back to the newest entry.
  void select(DialogAreaEntry? entry) {
    state = entry;
  }
}

/// Shows [entry] in the dialog area of [parentId], which may not be built yet:
/// the selection is only kept while something listens to it, so it is held
/// until the area takes over.
void selectInDialogArea(Ref ref, WindowId parentId, DialogAreaEntry entry) {
  final selection = selectedDialogForWindowProvider(parentId);
  final hold = ref.listen(selection, (_, _) {});
  ref.read(selection.notifier).select(entry);
  Timer(const Duration(seconds: 1), hold.close);
}

/// Keeps what the dialog area of [parentId] shows in front of what opens
/// next: without a choice, the area shows the newest.
void keepDialogAreaSelection(Ref ref, WindowId parentId) {
  final shown = ref.read(shownHostedTileProvider(parentId));
  if (shown != null) {
    selectInDialogArea(ref, parentId, HostedTileEntry(shown));
  }
}

/// The native application the dialog area of [parentId] shows, or `null` when
/// it shows something else: the selected one, or the newest when nothing is
/// selected. A floating dialog sits above it, and takes the keyboard.
@riverpod
ApplicationTileId? shownHostedTile(Ref ref, WindowId parentId) {
  final hosted = ref.watch(hostedTilesOfProvider(parentId));
  if (hosted.isEmpty) {
    return null;
  }
  final dialogIds = ref.watch(dialogSetForWindowProvider(parentId));
  if (_newestFloatingMetaWindowId(ref, dialogIds) != null) {
    return null;
  }
  final hasChooser = ref.watch(fileChooserForWindowProvider(parentId)) != null;
  return switch (ref.watch(selectedDialogForWindowProvider(parentId))) {
    HostedTileEntry(:final tileId) when hosted.contains(tileId) => tileId,
    DialogWindowEntry(:final dialogWindowId)
        when dialogIds.contains(dialogWindowId) =>
      null,
    // The area then shows its last entry.
    _ => hasChooser ? null : hosted.last,
  };
}

/// The meta window a tile should activate: the dialog its single focus node
/// hands the keyboard to, or `null` when no client should be activated (no
/// dialog, or the chooser is selected).
///
/// A selected chooser is drawn above every dialog, floating ones included, so
/// it always wins: no client is activated while it is shown.
///
/// A floating dialog — one the client declares a dialog, see
/// `isFloatingDialog` — floats over the tile and sits above everything else, so
/// it keeps the keyboard even when a tabbed-area dialog is the one selected; the
/// newest such dialog wins, being on top of the others. Otherwise the selected
/// tab's dialog is activated, defaulting to the newest dialog, which is what the
/// old floating stack always raised.
@riverpod
MetaWindowId? selectedDialogMetaWindowForWindow(Ref ref, WindowId parentId) {
  final dialogIds = ref.watch(dialogSetForWindowProvider(parentId));
  if (dialogIds.isEmpty) {
    return null;
  }

  final stored = ref.watch(selectedDialogForWindowProvider(parentId));
  if (stored is FileChooserEntry &&
      ref.watch(fileChooserForWindowProvider(parentId)) != null) {
    return null;
  }

  final floating = _newestFloatingMetaWindowId(ref, dialogIds);
  if (floating != null) {
    return floating;
  }

  if (stored is FileChooserEntry) {
    return null;
  }
  // The application shown over the tile takes the keyboard itself.
  if (ref.watch(shownHostedTileProvider(parentId)) != null) {
    return null;
  }
  var selected = dialogIds.last;
  if (stored is DialogWindowEntry) {
    for (final id in dialogIds) {
      if (id.uuid == stored.id) {
        selected = id;
        break;
      }
    }
  }
  try {
    return ref.watch(dialogWindowStateProvider(selected)).metaWindowId;
  } on Object {
    return null;
  }
}

/// The meta window of the newest floating dialog in [dialogIds], or `null` when
/// none of them floats.
MetaWindowId? _newestFloatingMetaWindowId(
  Ref ref,
  Iterable<DialogWindowId> dialogIds,
) {
  for (final dialogWindowId in dialogIds.toList().reversed) {
    try {
      final metaWindowId = ref
          .watch(dialogWindowStateProvider(dialogWindowId))
          .metaWindowId;
      if (isFloatingDialog(ref.watch(metaWindowStateProvider(metaWindowId)))) {
        return metaWindowId;
      }
    } on Object {
      continue;
    }
  }
  return null;
}
