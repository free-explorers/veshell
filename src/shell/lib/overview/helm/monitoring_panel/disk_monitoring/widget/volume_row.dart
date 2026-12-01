import 'dart:async';

import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume_request.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volume_requests.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volumes.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/space.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/widget/volume_usage_list.dart';
import 'package:shell/overview/helm/widget/usage_bar.dart';
import 'package:shell/overview/widget/overview_shortcuts.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/util/format_bytes.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/expandable_row.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// How full a volume is when its bar warns, and when it alarms.
const volumeWarningShare = 0.85;
const volumeAlarmShare = 0.95;

/// The colour of the bar of a volume [share] full; `null` for the usual one.
Color? volumeBarColor(ThemeData theme, double share) {
  if (share >= volumeAlarmShare) return theme.colorScheme.error;
  if (share >= volumeWarningShare) {
    return theme.brightness == Brightness.dark
        ? Colors.amber.shade400
        : Colors.amber.shade800;
  }
  return null;
}

/// A volume of the disks card: its name, its space, and mounting, unmounting
/// or ejecting it. A tap opens a mounted one in the overview's Files. One
/// that is not mounted is dimmed.
///
/// A mounted one opens as a card of its own on what takes its space.
class VolumeRow extends StatelessWidget {
  const VolumeRow(this.volume, {super.key});

  final Volume volume;

  @override
  Widget build(BuildContext context) {
    final screenId = CurrentScreenId.of(context);
    return ExpandableRow(
      builder: (context, {required isExpanded}) => Consumer(
        builder: (context, ref, _) {
          // The opened card is not built again with this row.
          final volume =
              ref.watch(
                volumesProvider.select(
                  (volumes) => volumes.firstWhereOrNull(
                    (volume) => volume.id == this.volume.id,
                  ),
                ),
              ) ??
              this.volume;
          final row = ExpandableContainer.of(context);
          void show(String path) {
            row.collapse();
            openOverviewDirectory(ref, screenId, path);
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _VolumeTile(
                volume,
                isExpanded: isExpanded,
                onShow: show,
                onToggle: row.toggle,
              ),
              if (isExpanded) VolumeUsageList(volume, onShow: show),
            ],
          );
        },
      ),
    );
  }
}

class _VolumeTile extends ConsumerWidget {
  const _VolumeTile(
    this.volume, {
    required this.isExpanded,
    required this.onShow,
    required this.onToggle,
  });

  final Volume volume;
  final bool isExpanded;
  final void Function(String path) onShow;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final mountPoint = volume.mountPoint;
    final space = volume.space;
    final share = space == null ? 0.0 : usedShare(space);
    final request = ref.watch(
      volumeRequestsProvider.select((requests) => requests[volume.id]),
    );
    final color = volume.isMounted ? null : theme.colorScheme.onSurfaceVariant;
    final failure = request?.failure;
    final String? details;
    if (space != null) {
      details = l10n.spaceFree(
        formatBytes(context, space.available),
        formatBytes(context, space.total),
      );
    } else if (!volume.isMounted) {
      details = l10n.volumeNotMounted(formatBytes(context, volume.size));
    } else {
      details = null;
    }

    return InkWell(
      onTap: mountPoint == null ? null : () => onShow(mountPoint),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 4),
        child: Row(
          spacing: 16,
          children: [
            ShellIcon(
              volume.isRemovable ? MdiIcons.usbFlashDrive : MdiIcons.harddisk,
              color: color,
            ),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 32),
                    child: Row(
                      spacing: 8,
                      children: [
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, constraints) => Row(
                              spacing: 8,
                              children: [
                                Expanded(
                                  child: Tooltip(
                                    message: _about(),
                                    child: Text(
                                      mountPoint == '/'
                                          ? l10n.system
                                          : volume.name,
                                      style: theme.textTheme.bodyLarge
                                          ?.copyWith(color: color),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                                if (details != null)
                                  // As wide as it needs, short of taking the
                                  // name's place.
                                  ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: constraints.maxWidth * 0.65,
                                    ),
                                    child: Text(
                                      details,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: share >= volumeAlarmShare
                                                ? theme.colorScheme.error
                                                : color,
                                          ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        ?_action(context, ref, request),
                        if (isExpanded || volume.isMounted)
                          IconButton.filledTonal(
                            onPressed: onToggle,
                            icon: ShellIcon(
                              isExpanded
                                  ? MdiIcons.chevronUp
                                  : MdiIcons.chevronDown,
                            ),
                            style: IconButton.styleFrom(
                              padding: EdgeInsets.zero,
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                      ],
                    ),
                  ),
                  if (space != null)
                    UsageBar(value: share, color: volumeBarColor(theme, share)),
                  if (failure != null)
                    Text(
                      switch (failure) {
                        VolumeFailure.busy => l10n.volumeBusy,
                        VolumeFailure.notAllowed => l10n.wifiNotAllowed,
                        VolumeFailure.failed => l10n.wifiRequestFailed,
                      },
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Where it is, and what it is made of.
  String _about() => [
    ?volume.mountPoint,
    [
      volume.model,
      volume.type,
      volume.device,
    ].where((part) => part.isNotEmpty).join(' · '),
  ].join('\n');

  Widget? _action(BuildContext context, WidgetRef ref, VolumeRequest? request) {
    final action = volume.action;
    if (action == null) return null;
    if (request?.isBusy ?? false) {
      return const Padding(
        padding: EdgeInsets.all(4),
        child: SizedBox.square(
          dimension: 24,
          child: CircularProgressIndicator(strokeWidth: 3),
        ),
      );
    }
    final l10n = context.l10n;
    void run() =>
        unawaited(ref.read(volumeRequestsProvider.notifier).run(volume));
    return switch (action) {
      VolumeAction.mount => TextButton(
        style: const ButtonStyle(visualDensity: VisualDensity.compact),
        onPressed: run,
        child: Text(l10n.mountVolume),
      ),
      VolumeAction.unmount || VolumeAction.eject => IconButton(
        tooltip: action == VolumeAction.eject
            ? l10n.ejectDrive
            : l10n.unmountVolume,
        visualDensity: VisualDensity.compact,
        iconSize: 20,
        onPressed: run,
        icon: const ShellIcon(MdiIcons.eject),
      ),
    };
  }
}
