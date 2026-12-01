import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/file_kind.dart';
import 'package:shell/file_explorer/widget/file_entry_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_node.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volume_usages.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/usage_scan.dart';
import 'package:shell/shared/util/format_bytes.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// How tall the list gets before it scrolls, like an opened monitoring card.
const _maxHeight = 400.0;

/// What takes a volume's space, under its opened row, the greediest first. A
/// directory opens on what is in it, and a file is shown where it is.
///
/// Flexible: it is a direct child of the opened row's column.
class VolumeUsageList extends HookConsumerWidget {
  const VolumeUsageList(this.volume, {required this.onShow, super.key});

  final Volume volume;

  /// Shows the directory at a path.
  final void Function(String path) onShow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usages = ref.read(volumeUsagesProvider.notifier);
    // After the frame: a provider does not change during it.
    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) usages.open(volume);
      });
      return null;
    }, [volume.id, volume.mountPoint]);
    final entered = useState(const <String>[]);

    final usage = ref.watch(
      volumeUsagesProvider.select((usages) => usages[volume.id]),
    );
    final mountPoint = volume.mountPoint;
    final tree = usage?.tree;
    if (usage == null || mountPoint == null) {
      return const Flexible(child: SizedBox.shrink());
    }
    final l10n = context.l10n;
    final nodes = tree?.descend(entered.value) ?? const <UsageNode>[];
    final names = [for (final node in nodes.skip(1)) node.name];
    final path = names.fold(mountPoint, UsageNode.childPath);
    final node = nodes.lastOrNull;

    final used = volume.space?.used ?? 0;
    // What the measure could not read, known once it is complete.
    final missing =
        node != null &&
            nodes.length == 1 &&
            usage.measuredAt != null &&
            used - node.size >= usageThreshold(used)
        ? used - node.size
        : 0;
    final total = (node?.size ?? 0) + missing;
    final rows = [
      if (node != null)
        for (final child in node.children)
          _UsageTile(
            key: ValueKey(child.name),
            name: child.name,
            kind: child.isDirectory
                ? FileKind.folder
                : fileKindForName(child.name),
            size: child.size,
            total: total,
            onTap: () => child.isDirectory
                ? entered.value = [...names, child.name]
                : onShow(path),
          ),
      if (node != null && node.smaller > 0)
        _UsageTile(name: l10n.usageSmaller, size: node.smaller, total: total),
      if (missing > 0)
        _UsageTile(name: l10n.usageNotAccessible, size: missing, total: total),
    ];
    final isEmpty = rows.isEmpty && node != null && !usage.isMeasuring;

    final background = Theme.of(context).colorScheme.surfaceContainer;
    return Flexible(
      // A shade lighter than the opened card; a Material, so the rows' ink
      // paints on it.
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: _maxHeight),
        child: Material(
          color: background,
          // The header scrolls with the rows, pinned, rather than being over
          // them: the card has no room for it yet while it opens.
          child: CustomScrollView(
            // Another directory starts from its top.
            key: ValueKey(path),
            shrinkWrap: true,
            slivers: [
              PinnedHeaderSliver(
                child: Material(
                  color: background,
                  child: _UsageHeader(
                    usage: usage,
                    path: names.isEmpty ? null : path,
                    onBack: () =>
                        entered.value = names.sublist(0, names.length - 1),
                    onShow: () => onShow(path),
                    onMeasure: () => usages.measure(volume),
                  ),
                ),
              ),
              if (isEmpty)
                SliverPadding(
                  padding: const EdgeInsets.all(24),
                  sliver: SliverToBoxAdapter(
                    child: Text(l10n.folderEmpty, textAlign: TextAlign.center),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.only(bottom: rows.isEmpty ? 0 : 8),
                sliver: SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) => rows[index],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the list is, how far the measure got, and taking it again.
class _UsageHeader extends StatelessWidget {
  const _UsageHeader({
    required this.usage,
    required this.path,
    required this.onBack,
    required this.onShow,
    required this.onMeasure,
  });

  final VolumeUsage usage;

  /// `null` for the volume itself.
  final String? path;
  final VoidCallback onBack;
  final VoidCallback onShow;
  final VoidCallback onMeasure;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final path = this.path;
    final String text;
    if (path != null) {
      text = path;
    } else if (usage.isMeasuring) {
      // A measure taken again only tells when it is complete.
      text = l10n.usageMeasuring(
        usage.measuredAt == null && usage.tree != null
            ? formatBytes(context, usage.tree!.size)
            : '',
      );
    } else if (usage.hasFailed) {
      text = l10n.wifiRequestFailed;
    } else {
      text = formatBytes(context, usage.tree?.size ?? 0);
    }
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(path == null ? 16 : 4, 4, 8, 4),
      child: Row(
        spacing: 4,
        children: [
          if (path != null)
            IconButton(
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              visualDensity: VisualDensity.compact,
              iconSize: 20,
              onPressed: onBack,
              icon: const ShellIcon(MdiIcons.arrowLeft),
            ),
          Expanded(
            child: Tooltip(
              message: path ?? '',
              child: Text(
                text.trim(),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: usage.hasFailed && path == null
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (path != null)
            IconButton(
              tooltip: l10n.usageOpenFolder,
              visualDensity: VisualDensity.compact,
              iconSize: 20,
              onPressed: onShow,
              icon: const ShellIcon(MdiIcons.folderOpen),
            ),
          if (usage.isMeasuring)
            const Padding(
              padding: EdgeInsets.all(10),
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
            )
          else
            IconButton(
              tooltip: l10n.usageMeasureAgain,
              visualDensity: VisualDensity.compact,
              iconSize: 20,
              onPressed: onMeasure,
              icon: const ShellIcon(MdiIcons.refresh),
            ),
        ],
      ),
    );
  }
}

/// One of what takes space, over the share it takes of all that is listed.
/// One that cannot be opened is dimmed.
class _UsageTile extends StatelessWidget {
  const _UsageTile({
    required this.name,
    required this.size,
    required this.total,
    this.kind,
    this.onTap,
    super.key,
  });

  final String name;
  final int size;
  final int total;
  final FileKind? kind;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = this.kind;
    final color = onTap == null ? theme.colorScheme.onSurfaceVariant : null;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 12, 8),
        child: Row(
          children: [
            if (kind == null)
              ShellIcon(MdiIcons.dotsHorizontal, color: color)
            else
              FileKindIcon(kind: kind),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 4,
                children: [
                  Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: color,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        formatBytes(context, size),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: color,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  LinearProgressIndicator(
                    value: total <= 0 ? 0 : (size / total).clamp(0, 1),
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(2),
                    color: color,
                  ),
                ],
              ),
            ),
            // Its room is kept, so that all bars end at the same place.
            SizedBox(
              width: 28,
              child: kind == FileKind.folder
                  ? const Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: ShellIcon(MdiIcons.chevronRight, size: 20),
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
