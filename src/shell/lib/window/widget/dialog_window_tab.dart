import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/capture/widget/hidden_from_captures.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/window/model/dialog_area_entry.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/widget/application_tile_tab.dart';
import 'package:shell/window/widget/tile_tab.dart';

/// The tab of dialog [windowId], a client's window attached to a tile, in that
/// tile's dialog area: a tile's tab, without what only a tile has (how it
/// shows its window, what it saved of it).
class DialogWindowTab extends ConsumerWidget {
  const DialogWindowTab({
    required this.windowId,
    required this.isSelected,
    super.key,
  });

  final DialogWindowId windowId;
  final bool isSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dialog = ref.watch(dialogWindowStateProvider(windowId));
    final window = ref.watchMetaWindowOrNull(dialog.metaWindowId);
    final tab = TileTab(
      icon: AppIconById(id: dialog.properties.appId),
      title: dialog.properties.title ?? context.l10n.unknown,
      isSelected: isSelected,
      onClose: () => _close(ref, dialog.metaWindowId),
      actions: [
        const SizedBox(width: 8),
        StopRecordingAction(window: dialog.metaWindowId),
        if (isSelected && window != null && isExtractableDialog(window))
          ExtractTabAction(onPressed: () => _extract(ref, windowId)),
      ],
    );
    return PrivateWindowArea(
      metaWindowId: dialog.metaWindowId,
      isLine: true,
      child: tab,
    );
  }
}

/// The menu of dialog [windowId]'s tab. Called while its tab is built: it
/// follows the dialog.
List<Widget> dialogWindowMenuItems(
  BuildContext context,
  WidgetRef ref,
  DialogWindowId windowId,
) {
  final metaWindowId = ref.watch(
    dialogWindowStateProvider(windowId).select((dialog) => dialog.metaWindowId),
  );
  final window = ref.watchMetaWindowOrNull(metaWindowId);
  return [
    if (window != null)
      executionLogsMenuItem(context, ref, pid: () => window.pid),
    if (window != null && isExtractableDialog(window))
      ExtractMenuItem(onPressed: () => _extract(ref, windowId)),
    CloseMenuItem(onPressed: () => _close(ref, metaWindowId)),
  ];
}

void _extract(WidgetRef ref, DialogWindowId windowId) => unawaited(
  ref.read(dialogWindowStateProvider(windowId).notifier).extractToTile(),
);

void _close(WidgetRef ref, MetaWindowId window) =>
    ref.read(metaWindowStateProvider(window).notifier).requestToClose();
