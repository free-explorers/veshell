import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:veshell_probe/src/connection.dart';
import 'package:veshell_probe/src/isolated.dart';
import 'package:veshell_probe/src/verify.dart';

/// Rebuilds the shell's Dart side alone, then starts the isolated instance
/// again as it was (fixture, size, settings, build), or a default one when
/// none is recorded.
///
/// `cargo build` compiles and links the whole embedder again after any Dart
/// change; the binary loads the Flutter bundle from where `flutter build`
/// writes it, so a Dart change alone does not need that. A binary older than
/// its Rust sources is refused, unless [allowStaleBinary].
///
/// A failed build leaves the running instance as it is.
Future<Map<String, Object?>> reloadIsolatedInstance(
  String repositoryRoot, {
  bool codegen = false,
  bool allowStaleBinary = false,
}) async {
  final previous = recordedIsolatedInstance(repositoryRoot);
  final options = optionsToReload(repositoryRoot);
  final profile = options.profile;
  final build = profile ? 'cargo build --profile profile' : 'cargo build';
  final binary = findVeshellBinary(repositoryRoot, profile: profile);
  if (binary == null) {
    throw ProbeError('No build of Veshell to reload: run `$build` first.');
  }
  final embedder = EmbedderBuild.read(binary);
  final mode = embedder.shellMode(repositoryRoot);
  if (!allowStaleBinary) {
    final changed = embedder.staleInputs(repositoryRoot);
    if (changed.isNotEmpty) {
      throw ProbeError(
        'The embedder changed since $binary was built '
        '(${changed.take(5).join(', ')}${changed.length > 5 ? ', …' : ''}): '
        'run `$build`, then `stop` and `start`. If it finds nothing to '
        'build, reload with --stale-binary.',
      );
    }
  }

  final seconds = <String, double>{};
  Future<void> step(String name, String tool, List<String> arguments) async {
    final result = await ToolStep(
      name,
      p.join(repositoryRoot, '.flutter_sdk', 'bin', tool),
      arguments,
      p.join('src', 'shell'),
    ).run(repositoryRoot);
    seconds[name] = result.elapsed.inMilliseconds / 1000;
    if (result.exitCode != 0) {
      throw ProbeError('$name failed:\n${outputTail(result.output)}');
    }
  }

  final shell = p.join(repositoryRoot, 'src', 'shell');
  final stamp = File(p.join(repositoryRoot, 'build', 'probe', 'codegen.stamp'));
  final generates =
      codegen ||
      !stamp.existsSync() ||
      stamp.readAsStringSync() != codegenFingerprint(shell);
  if (generates) {
    await step('pub get', 'flutter', ['pub', 'get']);
    final before = codegenFingerprint(shell, outputs: false);
    await step('build_runner', 'dart', [
      '--suppress-analytics',
      'run',
      'build_runner',
      'build',
    ]);
    // An input edited meanwhile may not be in the outputs: generate again
    // next time.
    if (codegenFingerprint(shell, outputs: false) == before) {
      stamp
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(codegenFingerprint(shell));
    }
  }
  final helper = Platform.environment['VESHELL_POLKIT_HELPER_PATH'];
  await step('flutter build', 'flutter', [
    'build',
    'linux',
    '--$mode',
    if (helper != null) '--dart-define=VESHELL_POLKIT_HELPER_PATH=$helper',
  ]);

  final clock = Stopwatch()..start();
  final instance = await restartIsolatedInstance(
    repositoryRoot,
    options,
    previous: previous,
  );
  seconds['restart'] = clock.elapsedMilliseconds / 1000;
  return {...instance.toJson(), 'codegen': generates, 'seconds': seconds};
}

/// What Cargo recorded of the build of a Veshell binary.
class EmbedderBuild {
  EmbedderBuild._({
    required this.inputs,
    required this.compiled,
    required this.scriptRan,
    required this.scriptOutput,
  });

  /// Reads the records Cargo keeps next to [binary].
  factory EmbedderBuild.read(String binary) {
    final directory = p.dirname(binary);
    try {
      final inputs = _dependencies(File('$binary.d').readAsLinesSync());
      // The build script's directory: the binary includes the bindings it
      // generates there.
      final script = p.dirname(
        p.dirname(
          inputs.firstWhere(
            (path) =>
                p.isWithin(p.join(directory, 'build'), path) &&
                p.basename(p.dirname(path)) == 'out',
          ),
        ),
      );
      // The binary is a hard link to the artifact named after its fingerprint.
      final artifact = Directory(p.join(directory, 'deps'))
          .listSync()
          .whereType<File>()
          .firstWhere(
            (file) =>
                RegExp(
                  r'^veshell-[0-9a-f]+$',
                ).hasMatch(p.basename(file.path)) &&
                FileSystemEntity.identicalSync(file.path, binary),
          );
      DateTime started(String unit) =>
          File(p.join(unit, 'invoked.timestamp')).lastModifiedSync();
      return EmbedderBuild._(
        inputs: inputs,
        compiled: started(
          p.join(directory, '.fingerprint', p.basename(artifact.path)),
        ),
        scriptRan: started(script),
        scriptOutput: File(p.join(script, 'output')).readAsLinesSync(),
      );
    } on Object catch (error) {
      if (error is! FileSystemException && error is! StateError) {
        rethrow;
      }
      throw ProbeError(
        "Cannot read Cargo's records of $binary ($error): build it again, "
        'then `stop` and `start` instead of `reload`.',
      );
    }
  }

  /// The files it was built from.
  final Set<String> inputs;

  /// When its compilation, and the build script's run before it, started: a
  /// file saved later may not be in it, even if older than the binary.
  final DateTime compiled;
  final DateTime scriptRan;

  /// What the build script printed for Cargo.
  final List<String> scriptOutput;

  /// The build mode of the shell bundle the binary loads, which `flutter
  /// build` writes in [repositoryRoot]; fails when it loads another one.
  String shellMode(String repositoryRoot) {
    String? variable(String name) {
      final prefix = 'cargo:rustc-env=$name=';
      return scriptOutput
          .where((line) => line.startsWith(prefix))
          .lastOrNull
          ?.substring(prefix.length);
    }

    final data = variable('VESHELL_DATA_DIR');
    final mode = variable('CARGO_PROFILE');
    final bundles = p.join(
      Directory(repositoryRoot).resolveSymbolicLinksSync(),
      'src/shell/build/linux',
    );
    if (data == null ||
        mode == null ||
        !p.isWithin(bundles, data) ||
        !data.endsWith('/$mode/bundle/data')) {
      throw ProbeError(
        'The binary loads the shell from ${data ?? 'an installed directory'}, '
        'which `reload` does not build: build it without VESHELL_PREBUILT_SHELL '
        'and VESHELL_DATA_DIR.',
      );
    }
    return mode;
  }

  /// The embedder's sources changed (or gone) since the build started,
  /// relative to [repositoryRoot]. The shell's own are left out: `flutter
  /// build` takes care of them.
  List<String> staleInputs(String repositoryRoot) {
    const rerun = 'cargo:rerun-if-changed=';
    final scriptInputs = {
      for (final line in scriptOutput)
        if (line.startsWith(rerun))
          p.join(repositoryRoot, line.substring(rerun.length)),
    };
    bool isEmbedders(String path) =>
        p.isWithin(repositoryRoot, path) &&
        !p.isWithin(p.join(repositoryRoot, 'src', 'shell'), path) &&
        !p.isWithin(p.join(repositoryRoot, 'build'), path);
    bool isStale(String path) {
      final stat = FileStat.statSync(path);
      return switch (stat.type) {
        FileSystemEntityType.notFound => true,
        // A directory's own time says nothing of its files.
        FileSystemEntityType.directory => false,
        _ =>
          stat.modified.isAfter(compiled) ||
              (scriptInputs.contains(path) && stat.modified.isAfter(scriptRan)),
      };
    }

    return [
      for (final path in {...inputs, p.join(repositoryRoot, 'Cargo.lock')})
        if (isEmbedders(path) && isStale(path))
          p.relative(path, from: repositoryRoot),
    ]..sort();
  }
}

/// The prerequisites in [lines] of a Make dependency file, where a space
/// inside a path is escaped.
Set<String> _dependencies(List<String> lines) => {
  for (final line in lines)
    if (line.contains(': '))
      for (final path
          in line.substring(line.indexOf(': ') + 2).split(RegExp(r'(?<!\\) +')))
        if (path.isNotEmpty) path.replaceAll(r'\ ', ' '),
};

final _generated = RegExp(r'\.(g|freezed)\.dart$');
final _codegenInput = RegExp(
  r'''^\s*(part\s+['"].*\.(g|freezed)\.dart['"]|enum\s+[A-Z])|\b(JsonConverter|fromJson|toJson)\b''',
  multiLine: true,
);

/// A fingerprint of what the code generation of the package at [shell]
/// reads, and of what it wrote (unless not [outputs]): while it stands, running
/// `build_runner` again would change nothing.
///
/// Its inputs are the `provider` and `model` directories (the shell's
/// `build.yaml`), and any other file with a generated part or a public enum,
/// a converter or a serialized class (the serializers using them depend on
/// their values and types).
String codegenFingerprint(String shell, {bool outputs = true}) {
  final files = [
    for (final name in ['build.yaml', 'pubspec.yaml', 'pubspec.lock'])
      File(p.join(shell, name)),
    ...Directory(p.join(shell, 'lib'))
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart')),
  ]..sort((a, b) => a.path.compareTo(b.path));
  // FNV-1a, on 64 bits.
  var hash = 0xcbf29ce484222325;
  void add(List<int> bytes) {
    for (final byte in bytes) {
      hash = (hash ^ byte) * 0x100000001b3;
    }
    hash = (hash ^ 0x100) * 0x100000001b3;
  }

  for (final file in files) {
    if (!file.existsSync()) {
      continue;
    }
    final path = p.relative(file.path, from: shell);
    final generated = _generated.hasMatch(path);
    if (generated && !outputs) {
      continue;
    }
    final bytes = file.readAsBytesSync();
    final directories = p.split(p.dirname(path));
    if (generated ||
        !path.endsWith('.dart') ||
        directories.contains('provider') ||
        directories.contains('model') ||
        _codegenInput.hasMatch(String.fromCharCodes(bytes))) {
      add(path.codeUnits);
      add(bytes);
    }
  }
  return hash.toRadixString(16);
}
