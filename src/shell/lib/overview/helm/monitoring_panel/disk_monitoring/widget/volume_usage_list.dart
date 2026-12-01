import 'dart:math';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/file_kind.dart';
import 'package:shell/file_explorer/widget/file_entry_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_node.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_summary.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volume_usages.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/usage_scan.dart';
import 'package:shell/shared/util/format_bytes.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// How tall the list gets before it scrolls, like an opened monitoring card.
const _maxHeight = 400.0;

/// What the list shows: a directory, or only what remains of it without its
/// items of at least [below] bytes.
typedef _Location = ({List<String> names, int? below});

/// What takes a volume's space, under its opened row, the greediest first
/// (see [summarizeUsage]). A directory opens on what takes its own, what
/// remains of one on what it is made of, and a file is shown where it is.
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
    // Where the list went through.
    final visited = useState(const <_Location>[]);

    final usage = ref.watch(
      volumeUsagesProvider.select((usages) => usages[volume.id]),
    );
    final mountPoint = volume.mountPoint;
    final tree = usage?.tree;
    if (usage == null || mountPoint == null) {
      return const Flexible(child: SizedBox.shrink());
    }
    final l10n = context.l10n;
    final location = visited.value.lastOrNull ?? (names: const [], below: null);
    final nodes = tree?.descend(location.names) ?? const <UsageNode>[];
    final names = [for (final node in nodes.skip(1)) node.name];
    final path = names.fold(mountPoint, UsageNode.childPath);
    final node = nodes.lastOrNull;

    final used = volume.space?.used ?? 0;
    // What the measure could not read, known once it is complete.
    final missing =
        node != null &&
            visited.value.isEmpty &&
            usage.measuredAt != null &&
            used - node.size >= usageThreshold(used)
        ? used - node.size
        : 0;
    final below = names.length == location.names.length ? location.below : null;
    final isWhole = names.isEmpty && below == null;
    // Of the volume, what is used from the start: what counts as big does
    // not change as the measure goes.
    final whole = isWhole ? max(used, node?.size ?? 0) : node?.size ?? 0;
    final big = usageBigSize(whole);
    final UsageSummary summary;
    if (node == null) {
      summary = (items: const [], smaller: 0);
    } else if (below != null) {
      summary = usageRest(node, below);
    } else {
      final items = summarizeUsage(node, total: whole, byRoot: !isWhole);
      // Nothing big in it: it is what it is made of.
      summary = items.items.every((item) => item.isRest && item.names.isEmpty)
          ? usageRest(node, node.size + 1)
          : items;
    }
    final total =
        summary.items.fold(summary.smaller, (sum, item) => sum + item.size) +
        missing;

    _UsageTile tile(UsageItem item) {
      final itemPath = item.names.fold(path, UsageNode.childPath);
      final parent = item.isRest
          ? itemPath
          : item.names
                .take(item.names.length - 1)
                .fold(path, UsageNode.childPath);
      final name = itemPath
          .split('/')
          .lastWhere((part) => part.isNotEmpty, orElse: () => '/');
      return _UsageTile(
        key: ValueKey((itemPath, item.isRest)),
        name: item.isRest ? l10n.usageRest(name) : name,
        // Told unless it is where the list is.
        // Relative to it, but for the volume's own list.
        parent: parent == path
            ? null
            : path != mountPoint && parent.startsWith('$path/')
            ? parent.substring(path.length + 1)
            : parent,
        kind: item.isDirectory ? FileKind.folder : fileKindForName(name),
        isRest: item.isRest,
        size: item.size,
        total: total,
        onTap: () => item.isDirectory
            ? visited.value = [
                ...visited.value,
                (
                  names: [...names, ...item.names],
                  below: item.isRest ? big : null,
                ),
              ]
            : onShow(parent),
      );
    }

    final rows = [
      for (final item in summary.items) tile(item),
      if (summary.smaller > 0)
        _UsageTile(
          name: l10n.usageSmaller,
          size: summary.smaller,
          total: total,
        ),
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
            key: ValueKey((path, below)),
            shrinkWrap: true,
            slivers: [
              PinnedHeaderSliver(
                child: Material(
                  color: background,
                  child: _UsageHeader(
                    usage: usage,
                    path: visited.value.isEmpty ? null : path,
                    isRest: below != null,
                    onBack: () => visited.value = visited.value.sublist(
                      0,
                      visited.value.length - 1,
                    ),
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
    required this.isRest,
    required this.onBack,
    required this.onShow,
    required this.onMeasure,
  });

  final VolumeUsage usage;

  /// `null` for the volume itself.
  final String? path;

  /// Whether it is on what remains of [path].
  final bool isRest;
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
      text = isRest ? l10n.usageRest(path) : path;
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
    this.parent,
    this.kind,
    this.isRest = false,
    this.onTap,
    super.key,
  });

  final String name;
  final int size;
  final int total;

  /// The directory it is in, or of a rest, the one it is of.
  final String? parent;
  final FileKind? kind;
  final bool isRest;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = this.kind;
    final parent = this.parent;
    final color = onTap == null ? theme.colorScheme.onSurfaceVariant : null;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 12, 8),
        child: Row(
          children: [
            if (kind == null)
              ShellIcon(MdiIcons.dotsHorizontal, color: color)
            else if (isRest)
              ShellIcon(
                MdiIcons.folderOutline,
                color: colorForFileKind(kind, theme.colorScheme),
              )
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
                  if (parent != null)
                    _PathText(
                      parent,
                      style: theme.textTheme.bodySmall!.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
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

/// A path on one line, without its first directories when it is too long: the
/// last ones tell more.
class _PathText extends StatelessWidget {
  const _PathText(this.path, {required this.style});

  final String path;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: path,
    child: LayoutBuilder(
      builder: (context, constraints) => Text(
        _fit(context, constraints.maxWidth),
        style: style,
        // A path reads the same in every language.
        textDirection: TextDirection.ltr,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );

  String _fit(BuildContext context, double width) {
    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    bool fits(String text) {
      painter
        ..text = TextSpan(
          text: text,
          style: DefaultTextStyle.of(context).style.merge(style),
        )
        ..layout();
      return painter.width <= width;
    }

    var text = path;
    final parts = path.split('/').where((part) => part.isNotEmpty).toList();
    while (parts.length > 1 && !fits(text)) {
      parts.removeAt(0);
      text = '…/${parts.join('/')}';
    }
    painter.dispose();
    return text;
  }
}
