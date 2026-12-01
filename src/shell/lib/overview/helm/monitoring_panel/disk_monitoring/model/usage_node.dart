import 'package:flutter/foundation.dart';

/// What a file, or a directory and what is under it, takes on its volume.
@immutable
class UsageNode {
  const UsageNode({
    required this.name,
    required this.size,
    this.isDirectory = false,
    this.children = const [],
    this.smaller = 0,
  });

  /// Absolute for what is mounted elsewhere than under its parent.
  final String name;

  /// In bytes, as allocated on the volume.
  final int size;
  final bool isDirectory;

  /// The greediest first; those too small to list add up to [smaller].
  final List<UsageNode> children;
  final int smaller;

  /// The path of [child], this being at [path].
  static String childPath(String path, String child) {
    if (child.startsWith('/')) return child;
    return path.endsWith('/') ? '$path$child' : '$path/$child';
  }

  /// The directories from this one down [names], as far as they still exist.
  List<UsageNode> descend(List<String> names) {
    final nodes = [this];
    for (final name in names) {
      final next = nodes.last.children
          .where((child) => child.isDirectory && child.name == name)
          .firstOrNull;
      if (next == null) break;
      nodes.add(next);
    }
    return nodes;
  }
}

/// What is known of what takes a volume's space.
@immutable
class VolumeUsage {
  const VolumeUsage({
    this.tree,
    this.measuredAt,
    this.isMeasuring = false,
    this.hasFailed = false,
  });

  /// What was measured last, or so far the first time.
  final UsageNode? tree;

  /// `null` until a measure is complete.
  final DateTime? measuredAt;
  final bool isMeasuring;
  final bool hasFailed;
}
