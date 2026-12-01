import 'package:flutter/foundation.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_node.dart';

/// The share of a directory its big items take for them to stand for it.
/// Under it, its space is spread over many small ones, and it is listed
/// itself.
const usageExplainedShare = 0.75;

/// The share of the whole up to which a directory may stand for several items.
/// Over it, it would hide where most of the space goes, and it is opened.
const usageGroupedShare = 0.5;

/// The size from which an item counts as a big one, out of [total].
int usageBigSize(int total) => (total / 100).ceil();

/// A file, a directory, or what remains of one whose big items are listed.
@immutable
class UsageItem {
  const UsageItem({
    required this.names,
    required this.size,
    this.isDirectory = false,
    this.isRest = false,
  });

  /// From the directory summarized, down to this.
  final List<String> names;
  final int size;
  final bool isDirectory;
  final bool isRest;
}

/// The `items`, the greediest first; the rest adds up to `smaller`.
typedef UsageSummary = ({List<UsageItem> items, int smaller});

/// The items that tell what takes the space of [root], out of [total]: each
/// directory is replaced by its big items (see [usageBigSize]) as long as
/// these explain it (see [usageExplainedShare]). Several items of a directory
/// are grouped as it, unless it is too large for that (see
/// [usageGroupedShare]); [byRoot], so is a single one, however deep. Nothing
/// counts twice, and all of it counts.
UsageSummary summarizeUsage(
  UsageNode root, {
  required int total,
  bool byRoot = false,
}) {
  final big = usageBigSize(total);

  UsageSummary split(UsageNode node, List<String> names) {
    final whole = (
      items: [
        UsageItem(names: names, size: node.size, isDirectory: node.isDirectory),
      ],
      smaller: 0,
    );
    final children = [
      for (final child in node.children)
        if (child.size >= big) child,
    ];
    final explained = children.fold(0, (sum, child) => sum + child.size);
    final isRoot = names.isEmpty;
    final mayGroup = !isRoot && node.size <= usageGroupedShare * total;
    if (!isRoot &&
        (children.isEmpty || explained < usageExplainedShare * node.size)) {
      return whole;
    }
    if (mayGroup && byRoot) return whole;
    final items = <UsageItem>[];
    var smaller = 0;
    for (final child in children) {
      final summary = split(child, [...names, child.name]);
      items.addAll(summary.items);
      smaller += summary.smaller;
    }
    final rest = node.size - explained;
    if (rest >= big) {
      items.add(
        UsageItem(names: names, size: rest, isDirectory: true, isRest: true),
      );
    } else {
      smaller += rest;
    }
    if (mayGroup && items.length > 1) return whole;
    return (items: items, smaller: smaller);
  }

  final summary = split(root, const []);
  return (
    items: summary.items..sort((a, b) => b.size.compareTo(a.size)),
    smaller: summary.smaller,
  );
}

/// What remains of [node] without its items of at least [big] bytes.
UsageSummary usageRest(UsageNode node, int big) => (
  items: [
    for (final child in node.children)
      if (child.size < big)
        UsageItem(
          names: [child.name],
          size: child.size,
          isDirectory: child.isDirectory,
        ),
  ],
  smaller: node.smaller,
);
