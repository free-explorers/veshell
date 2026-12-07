import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A tool a preview needs is not installed.
class MissingPreviewTool implements Exception {
  const MissingPreviewTool(this.package);

  /// The package to install, as the preview names it.
  final String package;

  @override
  String toString() => 'MissingPreviewTool($package)';
}

/// A tool ran but gave no usable result (failed, timed out, or cancelled).
class PreviewToolFailed implements Exception {
  const PreviewToolFailed(this.tool, this.exitCode);

  final String tool;
  final int exitCode;

  @override
  String toString() => 'PreviewToolFailed($tool, $exitCode)';
}

/// `timeout`'s exit code when the command was not found.
const _commandNotFound = 127;

/// Runs the external tools of one preview: each under `timeout`, which kills
/// the tool's whole process group when its time is up or when [cancel] asks,
/// so a converter that forks (`soffice`) does not outlive the preview.
class PreviewJob {
  PreviewJob({String Function(String tool)? resolve})
    : _resolve = resolve ?? _identity;

  static String _identity(String tool) => tool;

  final String Function(String tool) _resolve;
  final _running = <Process>{};
  var _cancelled = false;

  bool get isCancelled => _cancelled;

  /// Stops the tools still running; the runs fail with [PreviewToolFailed].
  void cancel() {
    _cancelled = true;
    for (final process in _running) {
      process.kill();
    }
  }

  /// Runs [tool] with [arguments] and answers its standard output. Throws
  /// [MissingPreviewTool] (naming [package]) when it is not installed, and
  /// [PreviewToolFailed] when it fails or takes longer than [timeout].
  Future<String> run(
    String tool,
    List<String> arguments, {
    required String package,
    required Duration timeout,
    String? workingDirectory,
  }) async {
    final output = StringBuffer();
    await _start(
      tool,
      arguments,
      package: package,
      timeout: timeout,
      workingDirectory: workingDirectory,
      onLine: (line) {
        output.writeln(line);
        return true;
      },
    );
    return output.toString();
  }

  /// Runs [tool] like [run], handing each line of its output to [onLine]
  /// until it answers false, which stops the tool: a listing read no
  /// further than needed.
  Future<void> lines(
    String tool,
    List<String> arguments, {
    required String package,
    required Duration timeout,
    required bool Function(String line) onLine,
  }) => _start(
    tool,
    arguments,
    package: package,
    timeout: timeout,
    onLine: onLine,
  );

  Future<void> _start(
    String tool,
    List<String> arguments, {
    required String package,
    required Duration timeout,
    required bool Function(String line) onLine,
    String? workingDirectory,
  }) async {
    if (_cancelled) {
      throw PreviewToolFailed(tool, -1);
    }
    final Process process;
    try {
      process = await Process.start('timeout', [
        '--kill-after=2',
        '${timeout.inMilliseconds / 1000}',
        _resolve(tool),
        ...arguments,
      ], workingDirectory: workingDirectory);
    } on ProcessException {
      // No `timeout` either: nothing can run.
      throw MissingPreviewTool(package);
    }
    _running.add(process);
    var stopped = false;
    final read = Completer<void>();
    final reading = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (!stopped && !onLine(line)) {
              stopped = true;
              process.kill();
            }
          },
          onDone: read.complete,
          onError: (Object _) {},
        );
    final errors = process.stderr.drain<void>().catchError((Object _) {});
    final exitCode = await process.exitCode;
    await read.future;
    await reading.cancel();
    await errors;
    _running.remove(process);
    if (stopped) {
      return;
    }
    if (exitCode == _commandNotFound) {
      throw MissingPreviewTool(package);
    }
    if (exitCode != 0 || _cancelled) {
      throw PreviewToolFailed(tool, exitCode);
    }
  }
}

/// A cache of what the tools make, one directory per file version and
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

  Future<void> _prune() async {
    try {
      final entries = [
        for (final entity in Directory(root).listSync())
          if (entity is Directory && !p.basename(entity.path).startsWith('.'))
            (entity, entity.statSync().modified),
      ];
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
