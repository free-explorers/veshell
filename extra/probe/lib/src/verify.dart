import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:veshell_probe/src/changed.dart';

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

/// The checks a change must pass (see `AGENTS.md`): [first] alone, as it
/// generates code the others read, then the [lanes] side by side, each in
/// order.
///
/// With [changed] (see `changedFiles`), only what tests those files: the
/// check for the loop before the whole gate.
typedef VerifyPlan = ({List<ToolStep> first, List<List<ToolStep>> lanes});

VerifyPlan verifyPlan(
  String repositoryRoot, {
  bool rust = true,
  bool dart = true,
  Set<String>? changed,
}) {
  final sdk = p.join(repositoryRoot, '.flutter_sdk', 'bin');
  final shellTests = changed == null
      ? const <String>[]
      : changedShellTests(repositoryRoot, changed);
  return (
    first: [
      // Builds the Dart side as well (see AGENTS.md: a single gate).
      if (rust) const ToolStep('cargo check', 'cargo', ['check'], '.'),
    ],
    lanes: [
      if (rust)
        [
          const ToolStep('cargo fmt', 'cargo', ['fmt', '--check'], '.'),
          if (changed == null || affectsRust(changed))
            const ToolStep('cargo test', 'cargo', ['test'], '.'),
        ],
      if (dart) ...[
        [
          ToolStep('dart format', p.join(sdk, 'dart'), const [
            'format',
            '--output=none',
            '--set-exit-if-changed',
            'lib',
            'test',
          ], 'src/shell'),
          if (changed == null || shellTests.isNotEmpty)
            ToolStep('flutter test', p.join(sdk, 'flutter'), [
              'test',
              '--reporter',
              'expanded',
              // Flutter's default is half the processors.
              '--concurrency',
              '${math.max(1, Platform.numberOfProcessors - 2)}',
              ...shellTests,
            ], 'src/shell'),
        ],
        // The probe itself: its own package, outside the shell's gate, and
        // resolved here so the steps below never depend on an earlier run.
        if (changed == null || affectsProbe(changed))
          [
            ToolStep('probe pub get', p.join(sdk, 'dart'), const [
              'pub',
              'get',
            ], 'extra/probe'),
            ToolStep('probe format', p.join(sdk, 'dart'), const [
              'format',
              '--output=none',
              '--set-exit-if-changed',
              'bin',
              'lib',
              'test',
            ], 'extra/probe'),
            ToolStep('probe analyze', p.join(sdk, 'dart'), const [
              'analyze',
            ], 'extra/probe'),
            ToolStep('probe test', p.join(sdk, 'dart'), const [
              'test',
            ], 'extra/probe'),
          ],
      ],
    ],
  );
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

/// Runs [plan] from [repositoryRoot]; the Flutter tests are compared with
/// [knownFailures]. Reports the steps in the plan's order; what a failed one
/// printed is kept whole in [logs]. Unless [wholeSuite], only some of the
/// Flutter tests are in the plan.
Future<Map<String, Object?>> verify(
  String repositoryRoot, {
  required VerifyPlan plan,
  required Set<String> knownFailures,
  required Directory Function() logs,
  bool wholeSuite = true,
}) async {
  late final directory = logs();
  Future<List<Map<String, Object?>>> runLane(List<ToolStep> steps) async => [
    for (final step in steps)
      _stepReport(
        step,
        await step.run(repositoryRoot),
        knownFailures,
        wholeSuite: wholeSuite,
        log: () => File(
          p.join(directory.path, '${step.name.replaceAll(' ', '-')}.log'),
        ),
      ),
  ];

  final results = [
    ...await runLane(plan.first),
    for (final lane in await Future.wait(plan.lanes.map(runLane))) ...lane,
  ];
  return {
    'ok': results.every((result) => result['ok'] == true),
    'steps': results,
  };
}

Map<String, Object?> _stepReport(
  ToolStep step,
  ({int exitCode, String output, Duration elapsed}) result,
  Set<String> knownFailures, {
  required bool wholeSuite,
  required File Function() log,
}) {
  var ok = result.exitCode == 0;
  Map<String, Object?>? flutter;
  if (step.name == 'flutter test') {
    final failing = failingTests(result.output);
    final introduced = failing.difference(knownFailures).toList()..sort();
    final fixed = knownFailures.difference(failing).toList()..sort();
    // The suite exits non-zero on the known failures: only new ones count.
    ok = introduced.isEmpty && (result.exitCode == 0 || failing.isNotEmpty);
    flutter = {
      'failing': failing.length,
      'newFailures': introduced,
      // Those that did not run have not passed.
      if (wholeSuite) 'knownFailuresNowPassing': fixed,
    };
  }
  return {
    'step': step.name,
    'exitCode': result.exitCode,
    'seconds': result.elapsed.inSeconds,
    ...?flutter,
    'ok': ok,
    if (!ok) ...{
      'outputTail': outputTail(result.output),
      'log': (log()..writeAsStringSync(result.output)).path,
    },
  };
}
