import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_node.dart';

/// How many rows are chosen for their size alone.
const usageRowCount = 20;

/// How deep rows go under each other. Opening one goes further.
const usageRowLevels = 4;

/// The share of what is listed under which an item shows in its own
/// directory's list only.
const usageNestedShare = 0.01;

/// The share of a directory a single one in it takes for both to be one row.
const usageCompactShare = 0.9;

/// A file, or a directory and the one that is nearly all of it, and so on.
@immutable
class UsageRow {
  const UsageRow({
    required this.parent,
    required this.names,
    required this.size,
    required this.isDirectory,
    required this.level,
  });

  /// The names from the directory listed down to where this is.
  final List<String> parent;

  /// The first one is of the size of the row.
  final List<String> names;
  final int size;
  final bool isDirectory;

  /// How many rows it is under.
  final int level;
}

class _Candidate {
  _Candidate(UsageNode node, this.parent, this.level)
    : size = node.size,
      isDirectory = node.isDirectory,
      names = [node.name],
      last = node {
    while (last.isDirectory) {
      final next = last.children.firstOrNull;
      if (next == null ||
          !next.isDirectory ||
          next.size < usageCompactShare * size) {
        break;
      }
      names.add(next.name);
      last = next;
    }
  }

  final List<String> parent;
  final int level;
  final int size;
  final bool isDirectory;
  final List<String> names;

  /// The directory the row stands for, down to the last of [names].
  UsageNode last;
  final children = <_Candidate>[];
}

/// What takes the space of [root], out of [total], as a tree, the greediest
/// first among those under the same row.
///
/// The rows are found from the greediest one down, each bringing what is in
/// it along, as `dust` does, until there are [usageRowCount]. What is directly
/// in [root] is always listed, so that all that is in it can be reached.
List<UsageRow> usageRows(UsageNode root, {required int total}) {
  final smallest = usageNestedShare * total;
  final top = [
    for (final child in root.children) _Candidate(child, const [], 0),
  ];
  final waiting = PriorityQueue<_Candidate>((a, b) {
    final order = b.size.compareTo(a.size);
    // A directory before what is in it.
    return order != 0 ? order : a.level.compareTo(b.level);
  })..addAll(top);
  final chosen = <_Candidate>{};
  while (chosen.length < usageRowCount && waiting.isNotEmpty) {
    final candidate = waiting.removeFirst();
    chosen.add(candidate);
    if (candidate.level + 1 >= usageRowLevels) continue;
    final path = [...candidate.parent, ...candidate.names];
    for (final child in candidate.last.children) {
      if (child.size < smallest) continue;
      candidate.children.add(_Candidate(child, path, candidate.level + 1));
    }
    waiting.addAll(candidate.children);
  }

  final rows = <UsageRow>[];
  void add(_Candidate candidate) {
    rows.add(
      UsageRow(
        parent: candidate.parent,
        names: candidate.names,
        size: candidate.size,
        isDirectory: candidate.isDirectory,
        level: candidate.level,
      ),
    );
    candidate.children.where(chosen.contains).forEach(add);
  }

  top.forEach(add);
  return rows;
}
