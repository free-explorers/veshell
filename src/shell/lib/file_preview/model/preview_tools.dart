import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// The helper gave no usable result (failed, timed out, or cancelled).
class PreviewToolFailed implements Exception {
  const PreviewToolFailed(this.kind, this.exitCode);

  final String kind;
  final int? exitCode;

  @override
  String toString() => 'PreviewToolFailed($kind, $exitCode)';
}

/// Runs `veshell preview` for one preview ([command], then the arguments of
/// a run), killing it when its time is up or when [cancel] asks: the
/// selection moved on.
class PreviewJob {
  PreviewJob(this.command);

  final List<String> command;
  final _running = <Process>{};
  var _cancelled = false;

  bool get isCancelled => _cancelled;

  /// Stops the run in progress; it fails with [PreviewToolFailed].
  void cancel() {
    _cancelled = true;
    for (final process in _running) {
      process.kill(ProcessSignal.sigkill);
    }
  }

  /// Runs the helper with [arguments], failing with [PreviewToolFailed] when
  /// it does or takes longer than [timeout]. Each line it prints goes to
  /// [onLine] as it comes: what it has made so far, such as a page.
  Future<void> run(
    List<String> arguments, {
    required Duration timeout,
    void Function(String line)? onLine,
  }) async {
    final kind = arguments.firstOrNull ?? '';
    if (_cancelled) {
      throw PreviewToolFailed(kind, null);
    }
    final Process process;
    try {
      process = await Process.start(command.first, [
        ...command.skip(1),
        ...arguments,
      ]);
    } on ProcessException {
      throw PreviewToolFailed(kind, null);
    }
    _running.add(process);
    final lines = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach((line) => onLine?.call(line))
        .catchError((Object _) {});
    unawaited(process.stderr.drain<void>().catchError((Object _) {}));
    final exitCode = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    // Every line read before the run ends: none comes after its result.
    await lines;
    _running.remove(process);
    if (exitCode != 0 || _cancelled) {
      throw PreviewToolFailed(kind, exitCode);
    }
  }
}

/// A cache of what the helper makes, one directory per file version and
/// recipe, under [root]: a file changed or moved makes a new entry, and the
/// oldest are dropped past [maxEntries].
class PreviewCache {
  const PreviewCache(this.root, {this.maxEntries = 200});

  final String root;
  final int maxEntries;

  /// The cached directory of [recipe] for [path] at [stat], made by [make]
  /// into an empty directory when missing. A directory is published whole
  /// once made, so a cancelled or failed [make] leaves nothing behind.
  Future<Directory> entry(
    String recipe,
    String path,
    FileStat stat,
    Future<void> Function(Directory directory) make,
  ) async {
    final key = _fnv1a64(
      '$recipe\u0000$path\u0000'
      '${stat.modified.microsecondsSinceEpoch}\u0000${stat.size}',
    );
    final directory = Directory(p.join(root, key));
    if (directory.existsSync()) {
      return directory;
    }
    await Directory(root).create(recursive: true);
    final staging = await Directory(root).createTemp('.$key-');
    try {
      await make(staging);
      try {
        await staging.rename(directory.path);
      } on FileSystemException {
        // Another preview of the same file published it first.
        if (!directory.existsSync()) {
          rethrow;
        }
      }
    } finally {
      if (staging.existsSync()) {
        await staging.delete(recursive: true);
      }
    }
    unawaited(_prune());
    return directory;
  }

  /// Removes the oldest entries beyond [maxEntries]. Asynchronous, and one
  /// at a time per cache: a burst of new entries prunes once or twice, never
  /// blocking a frame.
  Future<void> _prune() {
    if (_pruning.contains(root)) {
      return Future.value();
    }
    _pruning.add(root);
    return _pruneNow().whenComplete(() => _pruning.remove(root));
  }

  Future<void> _pruneNow() async {
    try {
      final entries = <(Directory, DateTime)>[];
      await for (final entity in Directory(root).list()) {
        if (entity is Directory && !p.basename(entity.path).startsWith('.')) {
          // Asynchronous on purpose: hundreds of stats would block a frame.
          // ignore: avoid_slow_async_io
          entries.add((entity, (await entity.stat()).modified));
        }
      }
      if (entries.length <= maxEntries) {
        return;
      }
      entries.sort((a, b) => a.$2.compareTo(b.$2));
      for (final (entity, _) in entries.take(entries.length - maxEntries)) {
        await entity.delete(recursive: true);
      }
    } on FileSystemException {
      // Best effort: the next preview prunes again.
    }
  }
}

/// The caches being pruned, by root.
final _pruning = <String>{};

/// The 64-bit FNV-1a hash of [text], in hexadecimal.
String _fnv1a64(String text) {
  // The VM's 64-bit integers wrap, as the hash wants.
  // ignore: avoid_js_rounded_ints
  var hash = 0xcbf29ce484222325;
  for (final byte in utf8.encode(text)) {
    hash ^= byte;
    hash *= 0x100000001b3;
  }
  // Two halves: a 64-bit int past 2^63 is negative, whatever its radix.
  String half(int bits) => bits.toRadixString(16).padLeft(8, '0');
  return half(hash >>> 32) + half(hash & 0xffffffff);
}
