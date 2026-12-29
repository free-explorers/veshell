import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

/// The compositor's own binary, to run one of its subcommands with. Once it is
/// replaced (a reinstall in a running session), its path reads `… (deleted)`:
/// the running one is reached through `/proc/self/exe`, as the compositor's
/// own helpers are (`own_executable`).
String ownExecutable() {
  final executable = Platform.resolvedExecutable;
  return File(executable).existsSync() ? executable : '/proc/self/exe';
}

/// The command that runs [command] as an application, not as a part of the
/// compositor: what is started directly would have the compositor's low OOM
/// score, and the kernel would end other applications first when memory runs
/// out. `veshell application` gives it an application's, and moves it to a
/// scope of its own if it can (`src/embedder/application_scope.rs`).
///
/// It keeps the process, but starts even if [command] cannot: see
/// [isInstalled].
List<String> asApplication(List<String> command) {
  final id = const Uuid().v4().replaceAll('-', '').substring(0, 12);
  return [
    ownExecutable(),
    'application',
    'app-veshell-opened-$id.scope',
    ...command,
  ];
}

/// Whether [program] is in the `PATH`, [path] in tests.
bool isInstalled(String program, {String? path}) =>
    (path ?? Platform.environment['PATH'] ?? '')
        .split(':')
        .where((directory) => directory.isNotEmpty)
        .any((directory) => File(p.join(directory, program)).existsSync());
