import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:shell/application/model/desktop_exec.dart';
import 'package:shell/application/model/launch_config.serializable.dart';
import 'package:shell/application/model/launch_scope_tracker.dart';
import 'package:shell/application/model/steam_game.dart';
import 'package:shell/application/model/terminal_emulator.dart';
import 'package:shell/application/model/terminal_program_policy.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/window/model/resume_context.serializable.dart';

/// A resume launch ready to hand to `AppLaunch`, plus the context it resolved.
class ResumeLaunchPlan {
  const ResumeLaunchPlan({
    required this.config,
    required this.context,
    this.scope,
    this.carriedOutBy,
  });

  final LaunchConfig config;
  final ResumeContext context;

  /// The systemd scope the application runs in when it leaves the launch's
  /// own cgroup (a Steam game, `flatpak run`, Chromium), so the tile can
  /// follow it after its own launch process exits.
  final ScopeIdentity? scope;

  /// Desktop ids of the application that carries the launch out (Steam for
  /// a Steam game): the launch runs as that application's, not the tile's,
  /// since it may start it.
  final Set<String>? carriedOutBy;
}

/// Builds the launch configuration for an application tile.
///
/// Order of resolution:
///
/// 1. a game Steam launched is started through Steam again, unless the tile
///    has a custom exec: a Proton game's captured argv is a Windows command
///    line, and a native game expects Steam's runtime and client;
/// 2. the tile's custom exec, else the desktop entry's `Exec`, is parsed as
///    an `Exec` line and its document field code is filled with the files the
///    tile was opened with ([resumedDocuments]);
/// 3. when there is neither, a program plain Wine ran is run again through
///    the same Wine build and configuration;
/// 4. otherwise the saved argv/executable is the fallback.
///
/// The working directory is the saved one when it still exists, then home,
/// then the compositor's cwd. Missing documents and missing executables are
/// dropped, never fatal.
ResumeLaunchPlan? buildResumeLaunchPlan({
  required ResumeContext? context,
  String? customExec,
  String? execTemplate,
  String? entryName,
  String? entryIcon,
  String? homeDirectory,
  String? appId,
  String? savedTitle,
  Map<String, String>? environment,
  bool Function(String path)? pathExists,
  bool Function(String path)? isDirectory,
  bool Function(String path)? isExecutable,
}) {
  final exists = pathExists ?? _entityExists;
  final executable = isExecutable ?? isExecutableFile;
  final variables = environment ?? Platform.environment;
  final saved = _recoverSurvivalWrapper(context ?? const ResumeContext());
  // A tile that has never been captured keeps the compositor cwd (the
  // historical launch behaviour) instead of jumping to home; home is the
  // fallback for a *saved* directory that disappeared.
  final workingDirectory = context == null
      ? null
      : _resolveWorkingDirectory(saved.workingDirectory, homeDirectory, exists);
  final resolved = saved.copyWith(workingDirectory: workingDirectory);

  final hasCustomExec = customExec != null && customExec.trim().isNotEmpty;
  final steamAppId = saved.steamAppId;
  if (!hasCustomExec && steamAppId != null) {
    return ResumeLaunchPlan(
      config: LaunchConfig(
        argv: steamGameCommand(
          steamAppId,
          environment: variables,
          isExecutable: executable,
        ),
        workingDirectory: workingDirectory,
      ),
      context: resolved,
      scope: ScopeIdentity.steamGame(steamAppId),
      carriedOutBy: steamDesktopIds,
    );
  }

  // The scope a launcher may move the application into names its desktop id.
  final applicationScope = appId == null || appId.isEmpty
      ? null
      : ScopeIdentity(appId);

  // A custom exec is the tile's own `Exec` line: the editor starts from the
  // entry's, and it resumes exactly like one.
  final template = hasCustomExec ? customExec : execTemplate;

  if (template != null && template.trim().isNotEmpty) {
    final exec = DesktopExec.parse(template);
    final argv = _expandExec(
      exec,
      documents: resumedDocuments(
        saved,
        exec,
        workingDirectory: workingDirectory,
        exists: exists,
        isDirectory: isDirectory,
      ),
      entryName: entryName,
      entryIcon: entryIcon,
    );
    if (argv.isNotEmpty) {
      final emulator = terminalEmulatorFor(
        executable: saved.executable,
        execTemplate: template,
        appId: appId,
        capturedArgv: saved.argv,
      );
      if (emulator != null) {
        if (!emulator.hasCommandArguments(exec.tokens)) {
          final suffix = _terminalProgramArguments(
            saved: saved,
            emulator: emulator,
            workingDirectory: workingDirectory,
            environment: variables,
            isExecutable: executable,
            title: savedTitle,
            // `wezterm` needs its `start` subcommand unless the command
            // already has it; every other terminal's suffix is the whole
            // syntax.
            includeSubcommand:
                emulator.name != 'wezterm' || !exec.tokens.contains('start'),
          );
          if (suffix != null) {
            argv.addAll(suffix);
          }
        }
      } else if (saved.terminal?.foreground != null) {
        matchingLog.info(
          'Unknown terminal for tile; resuming its shell without replaying '
          '"${saved.terminal!.foreground!.program}"',
        );
      }
      return ResumeLaunchPlan(
        config: LaunchConfig(argv: argv, workingDirectory: workingDirectory),
        context: resolved,
        scope: applicationScope,
      );
    }
  }

  // No desktop entry (or an unusable one). A Windows command line only runs
  // through Wine again.
  final wine = saved.wine;
  if (wine != null) {
    final command = _wineCommand(saved, wine, variables, executable);
    if (command != null) {
      return ResumeLaunchPlan(
        config: LaunchConfig(argv: command, workingDirectory: workingDirectory),
        context: resolved,
      );
    }
  }

  // Fall back to the captured command.
  final fallback = _fallbackArgv(
    saved: saved,
    workingDirectory: workingDirectory,
    exists: exists,
  );
  if (fallback.isEmpty) {
    return null;
  }
  return ResumeLaunchPlan(
    config: LaunchConfig(argv: fallback, workingDirectory: workingDirectory),
    context: resolved,
    scope: applicationScope,
  );
}

/// The command that runs the captured Windows program through Wine again, or
/// null when no Wine build is left to run it.
///
/// The Wine build the process ran is preferred: a runner (Lutris, Bottles)
/// ships its own, and the program and its prefix were set up for it. The
/// process ran as that build's preloader, which cannot start a program itself,
/// so its `wine` launcher next to it is used. The captured argv is the
/// program's Windows command line, passed as is: Wine resolves its drive
/// letters through the prefix. Its configuration is restored through `env`,
/// which keeps the launch an argument vector.
List<String>? _wineCommand(
  ResumeContext saved,
  WineResumeContext wine,
  Map<String, String> environment,
  bool Function(String path) isExecutable,
) {
  if (saved.argv.isEmpty) {
    return null;
  }
  final loader = _wineLoader(saved.executable, environment, isExecutable);
  if (loader == null) {
    matchingLog.warning(
      'No Wine left to run "${saved.argv.first}"; replaying its command line',
    );
    return null;
  }
  final variables = wine.environment.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  return [
    if (variables.isNotEmpty) ...[
      'env',
      for (final variable in variables) '${variable.key}=${variable.value}',
    ],
    loader,
    ...saved.argv,
  ];
}

/// The Wine launcher of the build [executable] belongs to, else the one on
/// `PATH`.
String? _wineLoader(
  String? executable,
  Map<String, String> environment,
  bool Function(String path) isExecutable,
) {
  if (executable != null &&
      path.isAbsolute(executable) &&
      _wineLoaderNames.contains(path.basename(executable))) {
    final directory = path.dirname(executable);
    for (final name in const ['wine', 'wine64']) {
      final candidate = path.join(directory, name);
      if (isExecutable(candidate)) {
        return candidate;
      }
    }
  }
  for (final name in const ['wine', 'wine64']) {
    final resolved = resolveExecutablePath(
      name,
      environment: environment,
      isExecutable: isExecutable,
    );
    if (resolved != null) {
      return resolved;
    }
  }
  return null;
}

/// Basenames a Wine process runs as; keep in sync with `WINE_LOADER_NAMES` in
/// `process_info.rs`.
const _wineLoaderNames = {
  'wine-preloader',
  'wine64-preloader',
  'wine',
  'wine64',
};

/// Whether the `Exec` line starts the captured process directly, so that a
/// path in the captured arguments is the user's and not a launcher's.
///
/// Compared by basename against argv[0] and the resolved executable. A
/// command hidden behind `flatpak run`, `snap run` or a shell cannot be
/// compared and is treated as a different program.
bool _entryRunsCapturedProgram(ResumeContext saved, DesktopExec exec) {
  final index = _execProgramIndex(exec.tokens);
  if (index == null) {
    return false;
  }
  final program = exec.tokens[index];
  final name = path.basename(program);
  if (_opaqueLaunchers.contains(name)) {
    return false;
  }
  return [
    saved.argv.firstOrNull,
    saved.executable,
  ].whereType<String>().any((captured) => path.basename(captured) == name);
}

/// Launchers whose own argv does not name the program they end up running.
const _opaqueLaunchers = {'flatpak', 'snap', 'sh', 'bash', 'dash', 'zsh'};

/// Where the program an `Exec` command line runs is, after an `env` prefix.
int? _execProgramIndex(List<String> tokens) {
  var index = 0;
  if (index < tokens.length && path.basename(tokens[index]) == 'env') {
    index++;
    while (index < tokens.length &&
        (tokens[index].startsWith('-') ||
            (tokens[index].contains('=') && !tokens[index].contains('/')))) {
      index++;
    }
  }
  return index < tokens.length ? index : null;
}

String? _resolveWorkingDirectory(
  String? saved,
  String? homeDirectory,
  bool Function(String path) exists,
) {
  if (saved != null && saved.isNotEmpty) {
    if (exists(saved)) {
      return saved;
    }
    matchingLog.info('Saved working directory "$saved" is gone');
  }
  if (homeDirectory != null &&
      homeDirectory.isNotEmpty &&
      exists(homeDirectory)) {
    return homeDirectory;
  }
  return null;
}

/// A saved argument and whether it looks like a document.
class _ClassifiedArgument {
  const _ClassifiedArgument(
    this.value, {
    required this.isDocument,
    required this.exists,
  });

  final String value;
  final bool isDocument;
  final bool exists;
}

List<_ClassifiedArgument> _classifyArguments(
  List<String> arguments,
  String? workingDirectory,
  bool Function(String path) exists,
) {
  return arguments.map((argument) {
    final isDocument = _looksLikeDocument(argument, workingDirectory, exists);
    if (!isDocument) {
      return _ClassifiedArgument(argument, isDocument: false, exists: true);
    }
    final valid = _documentExists(argument, workingDirectory, exists);
    if (!valid) {
      matchingLog.info('Saved document "$argument" is gone; skipping it');
    }
    return _ClassifiedArgument(argument, isDocument: true, exists: valid);
  }).toList();
}

bool _looksLikeDocument(
  String argument,
  String? workingDirectory,
  bool Function(String path) exists,
) {
  if (argument.isEmpty || argument.startsWith('-')) {
    return false;
  }
  final uri = Uri.tryParse(argument);
  if (uri != null && uri.hasScheme) {
    return true;
  }
  if (path.isAbsolute(argument) || argument.contains('/')) {
    return true;
  }
  if (path.extension(argument).isNotEmpty) {
    return true;
  }
  if (workingDirectory != null &&
      exists(path.join(workingDirectory, argument))) {
    return true;
  }
  return false;
}

bool _documentExists(
  String argument,
  String? workingDirectory,
  bool Function(String path) exists,
) {
  final uri = Uri.tryParse(argument);
  if (uri != null && uri.hasScheme) {
    if (uri.scheme != 'file') {
      // Remote URIs (http(s), ...) cannot be validated locally and are kept.
      return true;
    }
    return exists(uri.toFilePath());
  }
  final resolved = path.isAbsolute(argument)
      ? argument
      : workingDirectory == null
      ? argument
      : path.join(workingDirectory, argument);
  return exists(resolved);
}

/// The files [exec] is started with again.
///
/// Everything else in the captured command is left out: an `Exec` line is how
/// its application starts, and the application decides what it restores. A
/// saved option is an internal one or the line's own, a URL is what a browser
/// was first asked to show or a one-shot action (`discord://`, a login's
/// callback), and none says what the window holds now.
///
/// A file is reopened when it still exists and:
///
/// - the line takes documents (without a field code it is complete: a web
///   application's, `java -jar ...`);
/// - the tile started the process ([ResumeContext.ownsCommand]);
/// - it is neither the line's own argument, nor a directory after an option
///   the line does not have (`-profile <directory>`; a plain file there is as
///   likely a document after a flag), nor, when the process is not the line's
///   program, a file of that other program.
///
/// A terminal's arguments describe the emulator, not work to resume.
List<String> resumedDocuments(
  ResumeContext saved,
  DesktopExec exec, {
  required String? workingDirectory,
  required bool Function(String path) exists,
  bool Function(String path)? isDirectory,
}) {
  if (!exec.hasFileFieldCode || !saved.ownsCommand || saved.terminal != null) {
    return const [];
  }
  final programIndex = _execProgramIndex(exec.tokens) ?? 0;
  final own = exec.tokens
      .skip(programIndex + 1)
      .where((token) => !isFileFieldCode(token))
      .map((token) => token.replaceAll('%%', '%'))
      .toSet();
  final runsProgram = _entryRunsCapturedProgram(saved, exec);

  final directory = isDirectory ?? FileSystemEntity.isDirectorySync;

  final documents = <String>[];
  var mayBeValue = false;
  for (final argument in saved.arguments) {
    if (own.contains(argument)) {
      mayBeValue = false;
      continue;
    }
    if (argument.startsWith('-')) {
      mayBeValue = argument != '--' && !argument.contains('=');
      continue;
    }
    final isValue = mayBeValue;
    mayBeValue = false;
    if (!_isLocalFile(argument) ||
        !_looksLikeDocument(argument, workingDirectory, exists) ||
        (isValue && directory(argument)) ||
        (!runsProgram && saved.isProgramFile(argument))) {
      continue;
    }
    if (!_documentExists(argument, workingDirectory, exists)) {
      matchingLog.info('Saved document "$argument" is gone; skipping it');
      continue;
    }
    documents.add(argument);
  }
  return documents;
}

/// Whether [argument] can name a local file, as opposed to a remote or
/// application URI.
bool _isLocalFile(String argument) {
  final uri = Uri.tryParse(argument);
  return uri == null || !uri.hasScheme || uri.scheme == 'file';
}

List<String> _expandExec(
  DesktopExec exec, {
  required List<String> documents,
  String? entryName,
  String? entryIcon,
}) {
  final argv = <String>[];
  for (final token in exec.tokens) {
    switch (token) {
      case '%f':
        argv.addAll(documents.take(1).map(_asFileArgument));
      case '%u':
        argv.addAll(documents.take(1).map(_asUriArgument));
      case '%F':
        argv.addAll(documents.map(_asFileArgument));
      case '%U':
        argv.addAll(documents.map(_asUriArgument));
      case '%i':
        if (entryIcon != null && entryIcon.isNotEmpty) {
          argv
            ..add('--icon')
            ..add(entryIcon);
        }
      case '%c':
        if (entryName != null && entryName.isNotEmpty) {
          argv.add(entryName);
        }
      case '%k' || '%d' || '%D' || '%n' || '%N' || '%v' || '%m':
        // Deprecated/unsupported field codes carry no resume value.
        break;
      case '%%':
        argv.add('%');
      default:
        if (token.length == 2 && token.startsWith('%')) {
          // Unknown field code: dropping it is safer than launching the app
          // with a literal `%x` argument.
          break;
        }
        argv.add(token.replaceAll('%%', '%'));
    }
  }
  return argv;
}

List<String> _fallbackArgv({
  required ResumeContext saved,
  required String? workingDirectory,
  required bool Function(String path) exists,
}) {
  if (saved.argv.isNotEmpty) {
    final command = saved.argv.first;
    final classified = _classifyArguments(
      saved.argv.skip(1).toList(),
      workingDirectory,
      exists,
    );
    return [
      command,
      for (final argument in classified)
        if (!argument.isDocument || argument.exists) argument.value,
    ];
  }
  final executable = saved.executable;
  if (executable == null || executable.isEmpty) {
    return const [];
  }
  final classified = _classifyArguments(
    saved.arguments,
    workingDirectory,
    exists,
  );
  return [
    executable,
    for (final argument in classified)
      if (!argument.isDocument || argument.exists) argument.value,
  ];
}

/// Arguments appended to the terminal command to replay the saved foreground
/// program, or null when nothing safe can be replayed.
List<String>? _terminalProgramArguments({
  required ResumeContext saved,
  required TerminalEmulator emulator,
  required String? workingDirectory,
  required Map<String, String> environment,
  required bool Function(String path) isExecutable,
  required bool includeSubcommand,
  required String? title,
}) {
  final terminal = saved.terminal;
  final foreground = terminal?.foreground;
  if (terminal == null || foreground == null) {
    return null;
  }
  if (!isSafeTerminalProgram(foreground.program)) {
    matchingLog.info(
      'Not replaying "${foreground.program}": not on the terminal allowlist',
    );
    return null;
  }
  final program = resolveExecutablePath(
    foreground.program,
    workingDirectory: workingDirectory,
    environment: environment,
    isExecutable: isExecutable,
  );
  if (program == null) {
    matchingLog.warning(
      'Saved terminal program "${foreground.program}" is gone; '
      'resuming the shell only',
    );
    return null;
  }

  final shell = _resolveTerminalShell(
    terminal.shell,
    environment,
    isExecutable,
  );
  if (shell == null) {
    matchingLog.warning(
      'No usable shell to keep alive after "${foreground.program}"; '
      'resuming the shell only',
    );
    return null;
  }

  return [
    ...includeSubcommand
        ? emulator.commandArguments(workingDirectory)
        : emulator.suffixArguments(workingDirectory),
    ..._shellSurvivalCommand(
      shell,
      program,
      foreground.arguments,
      title: _resumeTitle(title, emulator, program),
    ),
  ];
}

/// The title a resumed program should show.
///
/// The saved window title usually names the foreground program (a shell's
/// prompt hook sets it). A title that is only the terminal emulator's own name
/// says nothing about the resumed work, so the program name replaces it.
String _resumeTitle(
  String? savedTitle,
  TerminalEmulator emulator,
  String program,
) {
  final saved = _sanitizedTitle(savedTitle);
  if (saved.isEmpty || saved.toLowerCase() == emulator.name) {
    return path.basename(program);
  }
  return saved;
}

String? _resolveTerminalShell(
  String? saved,
  Map<String, String> environment,
  bool Function(String path) isExecutable,
) {
  for (final candidate in [saved, environment['SHELL'], '/bin/sh']) {
    if (candidate == null || candidate.isEmpty) {
      continue;
    }
    if (!isTerminalShell(candidate)) {
      continue;
    }
    final resolved = resolveExecutablePath(
      candidate,
      environment: environment,
      isExecutable: isExecutable,
    );
    if (resolved != null) {
      return resolved;
    }
  }
  return null;
}

/// Runs [program] and then replaces the wrapper with the interactive shell, so
/// the terminal remains at a prompt when the program exits.
///
/// The wrapper also seeds the terminal title from [title] before starting the
/// program. The shell is what normally sets the title (its prompt hook), and it
/// does not run while the program is alive; without this the terminal keeps its
/// own name (`Alacritty`) instead of the restored program's title.
///
/// Keep the script in sync with `RESUME_WRAPPER_SCRIPT` in `process_info.rs`,
/// which unwraps this shape when capturing the resumed window again.
List<String> _shellSurvivalCommand(
  String shell,
  String program,
  List<String> arguments, {
  required String? title,
}) => [
  '/bin/sh',
  '-c',
  _shellSurvivalScript,
  shell,
  _sanitizedTitle(title),
  program,
  ...arguments,
];

const _shellSurvivalScript =
    r'if [ -n "$1" ]; then printf "\033]0;%s\007" "$1"; fi; '
    r'shift; "$@"; exec "$0"';

/// The wrapper used before process inspection learned to unwrap it.
const _legacyShellSurvivalScript = r'"$@"; exec "$0"';

/// Reconstructs the replay target from a survival wrapper saved in the tile's
/// argv by an older build.
///
/// Those builds captured the wrapper itself as the terminal, so the context has
/// a shell but no foreground program. Reading the wrapper back keeps the first
/// resume after the upgrade on the saved program instead of opening a fresh
/// shell.
ResumeContext _recoverSurvivalWrapper(ResumeContext context) {
  final terminal = context.terminal;
  if (terminal == null || terminal.foreground != null) {
    return context;
  }
  final argv = context.argv;
  for (var index = 1; index < argv.length; index++) {
    if (argv[index - 1] != '-c') {
      continue;
    }
    final int programIndex;
    if (argv[index] == _shellSurvivalScript) {
      programIndex = index + 3;
    } else if (argv[index] == _legacyShellSurvivalScript) {
      programIndex = index + 2;
    } else {
      continue;
    }
    if (programIndex >= argv.length) {
      continue;
    }
    final shell = argv[index + 1];
    final program = argv[programIndex];
    if (!isTerminalShell(shell) || program.isEmpty) {
      continue;
    }
    return context.copyWith(
      terminal: terminal.copyWith(
        shell: shell,
        foreground: ForegroundProgram(
          program: program,
          arguments: argv.skip(programIndex + 1).toList(),
        ),
      ),
    );
  }
  return context;
}

/// The window title can be arbitrary client text. Strip control characters so
/// it cannot inject another terminal escape sequence, and bound its length.
String _sanitizedTitle(String? title) {
  if (title == null) {
    return '';
  }
  final sanitized = title.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
  return sanitized.length > 200 ? sanitized.substring(0, 200) : sanitized;
}

String _asFileArgument(String document) {
  final uri = Uri.tryParse(document);
  return uri != null && uri.scheme == 'file' ? uri.toFilePath() : document;
}

String _asUriArgument(String document) {
  if (path.isAbsolute(document)) {
    return Uri.file(document).toString();
  }
  return document;
}

bool _entityExists(String target) =>
    FileSystemEntity.typeSync(target) != FileSystemEntityType.notFound;
