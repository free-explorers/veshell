import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

/// A program to run, as a step of `verify` or `reload`.
class ToolStep {
  const ToolStep(this.name, this.executable, this.arguments, this.directory);

  final String name;
  final String executable;
  final List<String> arguments;

  /// Relative to the repository root.
  final String directory;

  /// Runs it from [repositoryRoot].
  Future<({int exitCode, String output, Duration elapsed})> run(
    String repositoryRoot,
  ) async {
    final clock = Stopwatch()..start();
    final result = await Process.run(
      executable,
      arguments,
      workingDirectory: p.join(repositoryRoot, directory),
      // As the shell's build does (extra/build/shell.rs).
      environment: const {'FLUTTER_SUPPRESS_ANALYTICS': 'true'},
    );
    return (
      exitCode: result.exitCode,
      output: '${result.stdout}\n${result.stderr}',
      elapsed: clock.elapsed,
    );
  }
}

/// The last lines of a step's [output] that are not blank.
String outputTail(String output) {
  final lines = output
      .split('\n')
      .where((line) => line.trim().isNotEmpty)
      .toList();
  return lines.skip(math.max(0, lines.length - 40)).join('\n');
}

/// The checks a change must pass (see `AGENTS.md`), in order.
List<ToolStep> verifySteps(
  String repositoryRoot, {
  bool rust = true,
  bool dart = true,
}) {
  final sdk = p.join(repositoryRoot, '.flutter_sdk', 'bin');
  return [
    if (rust) ...[
      // Builds the Dart side as well (see AGENTS.md: a single gate).
      const ToolStep('cargo check', 'cargo', ['check'], '.'),
      const ToolStep('cargo fmt', 'cargo', ['fmt', '--check'], '.'),
      const ToolStep('cargo test', 'cargo', ['test'], '.'),
    ],
    if (dart) ...[
      ToolStep('dart format', p.join(sdk, 'dart'), [
        'format',
        '--output=none',
        '--set-exit-if-changed',
        'lib',
        'test',
      ], 'src/shell'),
      ToolStep('flutter test', p.join(sdk, 'flutter'), [
        'test',
        '--reporter',
        'expanded',
      ], 'src/shell'),
      // The probe itself: its own package, outside the shell's gate, and
      // resolved here so the steps below never depend on an earlier run.
      ToolStep('probe pub get', p.join(sdk, 'dart'), [
        'pub',
        'get',
      ], 'extra/probe'),
      ToolStep('probe format', p.join(sdk, 'dart'), [
        'format',
        '--output=none',
        '--set-exit-if-changed',
        'bin',
        'lib',
        'test',
      ], 'extra/probe'),
      ToolStep('probe analyze', p.join(sdk, 'dart'), [
        'analyze',
      ], 'extra/probe'),
      ToolStep('probe test', p.join(sdk, 'dart'), ['test'], 'extra/probe'),
    ],
  ];
}

/// The failing tests in an expanded `flutter test` report, as
/// `<file relative to test/>: <test name>`.
Set<String> failingTests(String report) {
  final failures = <String>{};
  final line = RegExp(r'^\d+:\d+ \+\d+(?: ~\d+)? -\d+: (.*) \[E\]$');
  for (final raw in report.split('\n')) {
    final match = line.firstMatch(raw.trimRight());
    if (match == null) {
      continue;
    }
    var name = match.group(1)!;
    // A test file that fails to load (does not compile).
    if (name.startsWith('loading ')) {
      failures.add('loading ${p.basename(name.substring('loading '.length))}');
      continue;
    }
    final testDirectory = name.indexOf('/test/');
    if (testDirectory >= 0) {
      name = name.substring(testDirectory + '/test/'.length);
    }
    failures.add(name);
  }
  return failures;
}

/// The known failures listed in [file]: one per line, `#` for comments.
Set<String> readKnownFailures(File file) {
  if (!file.existsSync()) {
    return {};
  }
  return {
    for (final line in file.readAsLinesSync())
      if (line.trim().isNotEmpty && !line.trimLeft().startsWith('#'))
        line.trim(),
  };
}

/// Runs [steps] from [repositoryRoot]; the Flutter tests are compared with
/// [knownFailures].
Future<Map<String, Object?>> verify(
  String repositoryRoot, {
  required List<ToolStep> steps,
  required Set<String> knownFailures,
  void Function(String message)? progress,
}) async {
  final results = <Map<String, Object?>>[];
  var ok = true;
  Map<String, Object?>? flutter;
  for (final step in steps) {
    progress?.call('${step.name}…');
    final result = await step.run(repositoryRoot);
    final output = result.output;
    var stepOk = result.exitCode == 0;
    final entry = <String, Object?>{
      'step': step.name,
      'exitCode': result.exitCode,
      'seconds': result.elapsed.inSeconds,
    };
    if (step.name == 'flutter test') {
      final failing = failingTests(output);
      final introduced = failing.difference(knownFailures).toList()..sort();
      final fixed = knownFailures.difference(failing).toList()..sort();
      // The suite exits non-zero on the known failures: only new ones count.
      stepOk =
          introduced.isEmpty && (result.exitCode == 0 || failing.isNotEmpty);
      flutter = {
        'failing': failing.length,
        'newFailures': introduced,
        'knownFailuresNowPassing': fixed,
      };
      entry.addAll(flutter);
    }
    entry['ok'] = stepOk;
    if (!stepOk) {
      entry['outputTail'] = outputTail(output);
    }
    ok &= stepOk;
    results.add(entry);
  }
  return {'ok': ok, 'steps': results};
}
