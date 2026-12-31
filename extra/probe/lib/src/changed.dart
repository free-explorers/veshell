import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:veshell_probe/src/connection.dart';

/// The shell's package, relative to the repository root.
const _shell = 'src/shell';

/// The files that differ from where the branch left `main`, committed or not,
/// relative to [repositoryRoot]; with the new ones, and the deleted ones.
Future<Set<String>> changedFiles(String repositoryRoot) async {
  Future<List<String>> git(List<String> arguments) async {
    final result = await Process.run(
      'git',
      arguments,
      workingDirectory: repositoryRoot,
    );
    if (result.exitCode != 0) {
      throw ProbeError('git ${arguments.first} failed: ${result.stderr}');
    }
    return '${result.stdout}'
        .split('\u0000')
        .expand((part) => part.split('\n'))
        .where((line) => line.isNotEmpty)
        .toList();
  }

  final base = (await git(['merge-base', 'main', 'HEAD'])).single;
  return {
    ...await git(['diff', '--name-only', '--no-renames', '-z', base]),
    ...await git(['ls-files', '--others', '--exclude-standard', '-z']),
  };
}

/// Whether one of [changed] can affect the Rust tests.
bool affectsRust(Set<String> changed) => changed.any(
  (file) =>
      file.startsWith('src/embedder/') ||
      file.startsWith('extra/build/') ||
      file.startsWith('extra/settings/') ||
      file == 'Cargo.toml' ||
      file == 'Cargo.lock',
);

/// Whether one of [changed] can affect the probe's own checks.
bool affectsProbe(Set<String> changed) =>
    changed.any((file) => file.startsWith('extra/probe/'));

/// The shell's tests among [changed], and those that import one of them
/// directly, relative to the shell's package.
///
/// Not those that reach one through other files: nearly every part of the
/// shell reaches the others, so that would be most of the suite. The whole
/// suite, before a pull request and on CI, covers them.
List<String> changedShellTests(String repositoryRoot, Set<String> changed) {
  final shell = p.join(repositoryRoot, _shell);
  final inShell = {
    for (final file in changed)
      if (p.isWithin(_shell, file)) p.relative(file, from: _shell),
  };
  return [
    for (final entry in Directory(
      p.join(shell, 'test'),
    ).listSync(recursive: true))
      if (entry is File && entry.path.endsWith('_test.dart'))
        if (p.relative(entry.path, from: shell) case final test
            when inShell.contains(test) ||
                _imports(test, entry.readAsStringSync()).any(inShell.contains))
          test,
  ]..sort();
}

final _import = RegExp(r"""^import\s+['"]([^'"]+)['"]""", multiLine: true);

/// The package's files that [source] imports.
Iterable<String> _imports(String source, String code) sync* {
  for (final match in _import.allMatches(code)) {
    final uri = match[1]!;
    if (uri.startsWith('package:shell/')) {
      yield p.join('lib', uri.substring('package:shell/'.length));
    } else if (!uri.contains(':')) {
      yield p.normalize(p.join(p.dirname(source), uri));
    }
  }
}
