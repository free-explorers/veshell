import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:veshell_probe/src/cli.dart';
import 'package:veshell_probe/src/compositor.dart';
import 'package:veshell_probe/src/changed.dart';
import 'package:veshell_probe/src/connection.dart';
import 'package:veshell_probe/src/contact_sheet.dart';
import 'package:veshell_probe/src/context.dart';
import 'package:veshell_probe/src/isolated.dart';
import 'package:veshell_probe/src/server.dart';
import 'package:veshell_probe/src/probe.dart';
import 'package:veshell_probe/src/reload.dart';
import 'package:veshell_probe/src/scenario.dart';
import 'package:veshell_probe/src/verify.dart';

void main() {
  group('addresses', () {
    test('normalize to the HTTP address, websocket ones too', () {
      expect(
        normalizeHttpUri(Uri.parse('http://127.0.0.1:12347')),
        Uri.parse('http://127.0.0.1:12347/'),
      );
      expect(
        normalizeHttpUri(Uri.parse('ws://127.0.0.1:12347/ws')),
        Uri.parse('http://127.0.0.1:12347/'),
      );
      expect(
        webSocketUri(Uri.parse('http://127.0.0.1:12347/')),
        Uri.parse('ws://127.0.0.1:12347/ws'),
      );
    });

    test('an explicit address is the only candidate', () async {
      expect(await candidateUris(explicit: Uri.parse('http://127.0.0.1:1/')), [
        Uri.parse('http://127.0.0.1:1/'),
      ]);
    });

    test('the environment and .vscode/vmService.json are candidates', () async {
      final root = Directory.systemTemp.createTempSync('probe-root');
      addTearDown(() => root.deleteSync(recursive: true));
      Directory(p.join(root.path, '.vscode')).createSync();
      File(
        p.join(root.path, '.vscode', 'vmService.json'),
      ).writeAsStringSync('{"uri":"http://127.0.0.1:2/"}');
      final candidates = await candidateUris(
        environment: {'VESHELL_VM_SERVICE_URL': 'http://127.0.0.1:1'},
        repositoryRoot: root.path,
      );
      expect(candidates.take(2), [
        Uri.parse('http://127.0.0.1:1/'),
        Uri.parse('http://127.0.0.1:2/'),
      ]);
    });
  });

  group('targets and actions', () {
    test('parse type, key and text criteria', () {
      final query = WidgetQuery.parse('type=AppEntry,text=Fire fox');
      expect(query.type, 'AppEntry');
      expect(query.text, 'Fire fox');
      expect(query.key, isNull);
      expect('$query', 'type=AppEntry,text=Fire fox');
      expect(() => WidgetQuery.parse('color=red'), throwsA(isA<ProbeError>()));
      expect(() => WidgetQuery.parse('launcher'), throwsA(isA<ProbeError>()));
    });

    test('a backslash escapes a comma in a value', () {
      final query = WidgetQuery.parse(r'text=Hello\, world,type=Text');
      expect(query.text, 'Hello, world');
      expect(query.type, 'Text');
      expect(WidgetQuery.parse(r'text=a\\b').text, r'a\b');
    });

    test(
      'the command line keeps options to the commands that take them',
      () async {
        // find takes no --via, tap no half point: usage errors, before any
        // instance is looked for.
        expect(await runCli(['find', '--via', 'flutter', 'key=a']), 64);
        expect(await runCli(['tap', '--x', '10']), 64);
      },
    );

    test('actions become act parameters', () {
      expect(actionParams({'key': 'Enter'}), {'action': 'key', 'key': 'Enter'});
      expect(actionParams({'type': 'fire'}), {
        'action': 'type',
        'text': 'fire',
        'clear': false,
      });
      expect(
        actionParams({
          'tap': {'key': 'launcher'},
        }),
        {'action': 'tap', 'key': 'launcher'},
      );
      expect(() => actionParams({'dance': true}), throwsA(isA<ProbeError>()));
    });
  });

  group('verify', () {
    const report = '''
00:24 +859 -7: /repo/src/shell/test/ephemeral_window_focus_test.dart: clicking the window hands it the keyboard [E]
00:24 +860 -7: /repo/src/shell/test/environment_variables_editor_test.dart: stages rows [E]
00:24 +861 -8: loading /repo/src/shell/test/broken_test.dart [E]
00:25 +864 -8: Some tests failed.
''';

    test('reads the failing tests of an expanded report', () {
      expect(failingTests(report), {
        'ephemeral_window_focus_test.dart: clicking the window hands it the keyboard',
        'environment_variables_editor_test.dart: stages rows',
        'loading broken_test.dart',
      });
    });

    test('reads the known failures, without comments', () {
      final file = File(
        p.join(Directory.systemTemp.createTempSync().path, 'known'),
      )..writeAsStringSync('# a comment\n\nfile.dart: a test\n');
      addTearDown(() => file.parent.deleteSync(recursive: true));
      expect(readKnownFailures(file), {'file.dart: a test'});
      expect(readKnownFailures(File('/nonexistent')), isEmpty);
    });

    test('the gate covers Rust and Dart, or either', () {
      List<String> names(List<ToolStep> steps) => [
        for (final step in steps) step.name,
      ];
      const rust = ['cargo fmt', 'cargo test'];
      const dart = [
        ['dart format', 'flutter test'],
        ['probe pub get', 'probe format', 'probe analyze', 'probe test'],
      ];
      final all = verifyPlan('/repo');
      expect(names(all.first), ['cargo check']);
      expect(all.lanes.map(names), [rust, ...dart]);
      final rustOnly = verifyPlan('/repo', dart: false);
      expect(names(rustOnly.first), ['cargo check']);
      expect(rustOnly.lanes.map(names), [rust]);
      final dartOnly = verifyPlan('/repo', rust: false);
      expect(dartOnly.first, isEmpty);
      expect(dartOnly.lanes.map(names), dart);
    });

    test('narrowed to a change, runs its tests alone', () {
      final root = Directory.systemTemp.createTempSync('changed');
      addTearDown(() => root.deleteSync(recursive: true));
      void write(String path, String content) =>
          File(p.join(root.path, 'src/shell/test', path))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(content);
      write('a_test.dart', "import 'package:shell/a.dart';");
      write('nested/b_test.dart', "import '../support/fakes.dart';");
      write('c_test.dart', "import 'package:shell/c.dart';");
      write('support/fakes.dart', "import 'package:shell/a.dart';");

      List<String> testsOf(Set<String> changed) =>
          changedShellTests(root.path, changed);
      expect(testsOf({'src/shell/lib/a.dart'}), ['test/a_test.dart']);
      expect(testsOf({'src/shell/test/support/fakes.dart'}), [
        'test/nested/b_test.dart',
      ]);
      expect(testsOf({'src/shell/test/c_test.dart'}), ['test/c_test.dart']);

      Map<String, List<String>> steps(Set<String> changed) => {
        for (final lane in verifyPlan(root.path, changed: changed).lanes)
          for (final step in lane) step.name: step.arguments,
      };
      final dart = steps({'src/shell/lib/a.dart'});
      expect(dart.keys, ['cargo fmt', 'dart format', 'flutter test']);
      expect(dart['flutter test']!.last, 'test/a_test.dart');
      // Without a test of its own, never the whole suite.
      final rust = steps({'src/embedder/main.rs'});
      expect(rust.keys, ['cargo fmt', 'cargo test', 'dart format']);
      expect(steps({'extra/probe/lib/a.dart'}).keys, contains('probe test'));
    });

    test('a failing step fails the gate, and the others still run', () async {
      ToolStep shell(String name, String command) =>
          ToolStep(name, '/bin/sh', ['-c', command], '.');
      final logs = Directory.systemTemp.createTempSync('verify');
      addTearDown(() => logs.deleteSync(recursive: true));
      final report = await verify(
        '/',
        plan: (
          first: [shell('first', 'exit 0')],
          lanes: [
            [shell('fails', 'echo why; exit 3'), shell('after', 'exit 0')],
            [shell('beside', 'exit 0')],
          ],
        ),
        knownFailures: const {},
        logs: () => logs,
      );
      final steps = (report['steps']! as List).cast<Map<String, Object?>>();
      expect(report['ok'], isFalse);
      expect(
        [for (final step in steps) (step['step'], step['ok'])],
        [('first', true), ('fails', false), ('after', true), ('beside', true)],
      );
      expect(steps[1]['outputTail'], 'why');
      expect(logs.listSync().map((file) => file.path), [steps[1]['log']]);
      expect(File('${steps[1]['log']}').readAsStringSync(), contains('why'));
    });

    test('the repository known failures parse', () {
      final root = findRepositoryRoot();
      expect(root, isNotNull);
      final known = readKnownFailures(
        File(p.join(root!, 'extra', 'probe', 'known_failures.txt')),
      );
      // The list is empty once every known failure is fixed: only its entries'
      // shape is checked.
      expect(known.every((line) => line.contains('.dart: ')), isTrue);
    });
  });

  test('a contact sheet lays frames out in a labelled grid', () {
    Uint8List frame(int red) => img.encodePng(
      img.Image(width: 960, height: 540)..clear(img.ColorRgb8(red, 0, 0)),
    );
    final sheet = img.decodePng(
      composeContactSheet(
        [frame(255), frame(128), frame(64), frame(0)],
        ['#0', '#1', '#2', '#3'],
      ),
    )!;
    // Three columns of 480 px wide cells (scaled from 960), two rows.
    expect(sheet.width, 3 * contactSheetCellWidth + 4 * 4);
    expect(sheet.height, 2 * 270 + 3 * 4);
    // The second cell's middle is its frame's red.
    final pixel = sheet.getPixel(4 + 480 + 4 + 240, 4 + 135);
    expect(pixel.r, 128);
  });

  group('tool server', () {
    final session = ProbeSession(repositoryRoot: '/nonexistent');

    test('initializes with the client protocol version', () async {
      final reply = (await handleToolMessage(session, {
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-03-26'},
      }))!;
      final result = reply['result']! as Map;
      expect(result['protocolVersion'], '2025-03-26');
      expect((result['capabilities']! as Map).containsKey('tools'), isTrue);
    });

    test('lists every tool with an object schema', () async {
      final reply = (await handleToolMessage(session, {
        'id': 2,
        'method': 'tools/list',
      }))!;
      final tools = (reply['result']! as Map)['tools']! as List;
      expect(
        tools.map((tool) => (tool as Map)['name']),
        containsAll(['find', 'animate', 'verify']),
      );
      for (final tool in tools.cast<Map>()) {
        expect((tool['inputSchema']! as Map)['type'], 'object');
      }
    });

    test('ignores notifications and rejects unknown methods', () async {
      expect(
        await handleToolMessage(session, {
          'method': 'notifications/initialized',
        }),
        isNull,
      );
      final reply = (await handleToolMessage(session, {
        'id': 3,
        'method': 'nope',
      }))!;
      expect((reply['error']! as Map)['code'], -32601);
    });

    test('a failing tool is an error result, not a protocol error', () async {
      final reply = (await handleToolMessage(session, {
        'id': 4,
        'method': 'tools/call',
        'params': {'name': 'no-such-tool', 'arguments': <String, Object?>{}},
      }))!;
      final result = reply['result']! as Map;
      expect(result['isError'], isTrue);
      expect('${(result['content']! as List).first}', contains('Unknown tool'));
    });

    test('malformed params are tolerated, not thrown', () async {
      final reply = (await handleToolMessage(session, {
        'id': 5,
        'method': 'tools/call',
        'params': {'name': 'no-such-tool', 'arguments': 'oops'},
      }))!;
      expect((reply['result']! as Map)['isError'], isTrue);
      final listed = (await handleToolMessage(session, {
        'id': 6,
        'method': 'tools/list',
        'params': 'oops',
      }))!;
      expect(listed['result'], isNotNull);
    });
  });

  group('isolated instance', () {
    test("its bus starts services away from the developer's display", () {
      final environment = privateBusEnvironment({
        'HOME': '/tmp/veshell-probe-x/home',
        'WAYLAND_DISPLAY': 'wayland-1',
        'DISPLAY': ':0',
      });
      expect(environment['HOME'], '/tmp/veshell-probe-x/home');
      expect(environment['WAYLAND_DISPLAY'], isNot('wayland-1'));
      expect(environment['WAYLAND_DISPLAY'], isNotEmpty);
      expect(environment, isNot(contains('DISPLAY')));
    });

    test('its environment keeps it in its own directory', () {
      final environment = isolatedEnvironment(
        base: {
          'HOME': '/home/me',
          'WAYLAND_DISPLAY': 'wayland-1',
          'XDG_SESSION_ID': '2',
          'XDG_SEAT': 'seat0',
          'XDG_VTNR': '2',
          'VESHELL_VM_SERVICE_URL': 'http://127.0.0.1:12346/',
          'VESHELL_VSCODE_DEBUG': 'true',
          'XDG_DATA_DIRS': '/usr/local/share:/usr/share',
        },
        root: '/tmp/veshell-probe-x',
        fixtureShare: '/repo/extra/probe/fixtures/two-apps/share',
      );
      expect(environment['VESHELL_CONFIG_DIR'], '/tmp/veshell-probe-x/config');
      expect(environment['XDG_CONFIG_HOME'], '/tmp/veshell-probe-x/xdg-config');
      expect(environment['XDG_DATA_HOME'], '/tmp/veshell-probe-x/xdg-data');
      expect(
        environment['XDG_DATA_DIRS'],
        '/repo/extra/probe/fixtures/two-apps/share:/tmp/veshell-probe-x/system-share',
      );
      expect(environment['VESHELL_BACKEND'], 'winit');
      // The host's system bus is shared: the shell only reads it, and no
      // login session, seat or VT is the instance's.
      expect(environment['VESHELL_PROBE_ISOLATED'], '1');
      for (final name in ['XDG_SESSION_ID', 'XDG_SEAT', 'XDG_VTNR']) {
        expect(environment.containsKey(name), isFalse, reason: name);
      }
      // Its own home and session bus: nothing written to the user's, no
      // media keys or notifications exchanged with the user's session.
      expect(environment['HOME'], '/tmp/veshell-probe-x/home');
      expect(
        environment['DBUS_SESSION_BUS_ADDRESS'],
        'unix:path=/tmp/veshell-probe-x/bus',
      );
      // The display to nest in is kept; the parent's probe address is not,
      // nor what would make it rewrite .vscode/vmService.json.
      expect(environment['WAYLAND_DISPLAY'], 'wayland-1');
      expect(environment.containsKey('VESHELL_VM_SERVICE_URL'), isFalse);
      expect(environment.containsKey('VESHELL_VSCODE_DEBUG'), isFalse);
    });

    test('its processes are told apart by its directory, not their name', () {
      final program = p.basename(
        File('/proc/$pid/cmdline').readAsStringSync().split('\u0000').first,
      );
      expect(isOwnProcess(pid, program), isTrue);
      // The same program, but not started for this instance.
      expect(
        isOwnProcess(pid, program, marker: 'veshell-probe-not-this-one'),
        isFalse,
      );
      expect(isOwnProcess(pid, 'not-$program'), isFalse);
    });

    test('its user directories and shared system data are laid out', () {
      final root = Directory.systemTemp.createTempSync('veshell-probe-test');
      addTearDown(() => root.deleteSync(recursive: true));
      final system = Directory(p.join(root.path, 'system'))..createSync();
      for (final name in ['icons', 'fonts', 'applications']) {
        Directory(p.join(system.path, name)).createSync();
      }
      final instance = p.join(root.path, 'instance');
      prepareIsolatedRoot(instance, systemShare: system.path);

      final userDirs = File(
        p.join(instance, 'xdg-config', 'user-dirs.dirs'),
      ).readAsStringSync();
      expect(
        userDirs,
        contains('XDG_VIDEOS_DIR="${p.join(instance, 'home', 'Videos')}"'),
      );
      expect(
        Directory(p.join(instance, 'home', 'Videos')).existsSync(),
        isTrue,
      );
      // The system's icons and fonts, never its applications.
      final shared = Directory(
        p.join(instance, 'system-share'),
      ).listSync().map((entry) => p.basename(entry.path)).toSet();
      expect(shared, {'icons', 'fonts'});
    });

    test('no recorded instance means none running', () {
      final root = Directory.systemTemp.createTempSync('probe-root');
      addTearDown(() => root.deleteSync(recursive: true));
      expect(runningIsolatedInstance(root.path), isNull);
      expect(runningIsolatedInstance(null), isNull);
    });
  });

  group('reload', () {
    late String root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('probe-reload').path;
      addTearDown(() => Directory(root).deleteSync(recursive: true));
    });
    File write(String path, String content) => File(p.join(root, path))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);

    // A build whose script started at 1:00 and compilation at 2:00, for a
    // binary linked at 3:00.
    DateTime at(int hour, [int minute = 0]) =>
        DateTime(2026, 1, 1, hour, minute);
    EmbedderBuild build(List<String> inputs, {String? data}) {
      const target = 'build/target/debug';
      const script = '$target/build/veshell-0a';
      final generated = write('$script/out/embedder.rs', '');
      write('$script/invoked.timestamp', '').setLastModifiedSync(at(1));
      write(
        '$script/output',
        [
          'cargo:rerun-if-changed=extra/build/mod.rs',
          'cargo:rustc-env=CARGO_PROFILE=profile',
          'cargo:rustc-env=VESHELL_DATA_DIR='
              '${data ?? '$root/src/shell/build/linux/x64/profile/bundle/data'}',
        ].join('\n'),
      );
      final binary = write('$target/veshell', '')..setLastModifiedSync(at(3));
      final artifact = p.join(root, target, 'deps', 'veshell-0b');
      Directory(p.dirname(artifact)).createSync(recursive: true);
      expect(Process.runSync('ln', ['-f', binary.path, artifact]).exitCode, 0);
      write(
        '$target/.fingerprint/veshell-0b/invoked.timestamp',
        '',
      ).setLastModifiedSync(at(2));
      write('Cargo.lock', '').setLastModifiedSync(at(0));
      final paths = [
        for (final input in inputs) p.join(root, input).replaceAll(' ', r'\ '),
      ];
      write(
        '$target/veshell.d',
        '${binary.path}: ${paths.join(' ')} ${generated.path} '
            '$root/src /usr/include/stdio.h\n',
      );
      return EmbedderBuild.read(binary.path);
    }

    test('refuses a binary whose sources changed since its build started', () {
      const rust = 'src/embedder/a b.rs';
      const script = 'extra/build/mod.rs';
      const dart = 'src/shell/lib/main.dart';
      void save(String path, DateTime time) =>
          write(path, '').setLastModifiedSync(time);
      save(rust, at(0));
      save(script, at(0));
      save(dart, at(4));
      final embedder = build([rust, script, dart]);
      expect(embedder.staleInputs(root), isEmpty);

      // Saved while it was compiling: older than the binary, not in it.
      save(rust, at(2, 30));
      expect(embedder.staleInputs(root), [rust]);
      File(p.join(root, rust)).deleteSync();
      expect(embedder.staleInputs(root), [rust]);
      // Saved between the script's start and the compilation's: too late for
      // the script alone.
      save(rust, at(1, 30));
      save(script, at(1, 30));
      expect(embedder.staleInputs(root), [script]);
    });

    test('builds the bundle the binary loads, or refuses', () {
      expect(build([]).shellMode(root), 'profile');
      expect(
        () => build([], data: '/opt/shell/data').shellMode(root),
        throwsA(isA<ProbeError>()),
      );
      expect(
        () => EmbedderBuild.read(write('other/veshell', '').path),
        throwsA(isA<ProbeError>()),
      );
    });

    test('a failed restart keeps the options, unless forgotten', () async {
      expect(optionsToReload(root).fixture, defaultFixture);
      await expectLater(
        restartIsolatedInstance(
          root,
          const LaunchOptions(fixture: 'other', profile: true),
          previous: null,
        ),
        throwsA(isA<ProbeError>()),
      );
      expect(optionsToReload(root).fixture, 'other');
      expect(optionsToReload(root).profile, isTrue);
      forgetFailedRestart(root);
      expect(optionsToReload(root).fixture, defaultFixture);
    });

    test('generates code again only when its inputs or outputs change', () {
      write('lib/a/widget/plain.dart', 'class A {}');
      write('lib/a/provider/p.dart', "part 'p.g.dart';");
      write('lib/a/provider/p.g.dart', '// generated');
      write('lib/a/model/m.dart', 'class M {}');
      var last = codegenFingerprint(root);
      void expectChange(bool changes, String path, String content) {
        write(path, content);
        final now = codegenFingerprint(root);
        expect(now, changes ? isNot(last) : last, reason: path);
        last = now;
      }

      expectChange(false, 'lib/a/widget/plain.dart', 'class B {}');
      expectChange(false, 'lib/a/widget/plain.dart', 'enum _E { a }');
      expectChange(true, 'lib/a/widget/plain.dart', 'enum E { a }');
      expectChange(
        true,
        'lib/a/widget/plain.dart',
        'class C implements JsonConverter<A, Map> {}',
      );
      expectChange(true, 'lib/a/provider/p.dart', "part 'p.g.dart'; // new");
      expectChange(true, 'lib/a/model/m.dart', 'class N {}');
      expectChange(true, 'lib/a/model/n.dart', '');
      expectChange(true, 'pubspec.lock', 'x');
      final inputs = codegenFingerprint(root, outputs: false);
      expectChange(true, 'lib/a/provider/p.g.dart', '// other');
      expect(codegenFingerprint(root, outputs: false), inputs);
    });

    test('an instance is recorded with what starts it again', () {
      final instance = IsolatedInstance(
        pid: 1,
        url: Uri.parse('http://127.0.0.1:1/'),
        root: '/tmp/x',
        options: const LaunchOptions(
          size: null,
          profile: true,
          settings: {'a': 1},
        ),
        log: '/tmp/x/log',
      );
      write('build/probe/instance.json', jsonEncode(instance.toJson()));
      expect(runningIsolatedInstance(root), isNull);
      // A scenario's is another one.
      expect(recordedIsolatedInstance(root, name: 'scenario-a'), isNull);
      final options = recordedIsolatedInstance(root)!.options;
      expect(options.fixture, defaultFixture);
      expect(options.size, isNull);
      expect(options.profile, isTrue);
      expect(options.settings, {'a': 1});
    });
  });

  group('steps', () {
    test('are a list, or a map with steps, in YAML or JSON', () {
      expect(parseSteps('- key: Enter\n- settle:'), [
        {'key': 'Enter'},
        {'settle': null},
      ]);
      expect(parseSteps('{"steps": [{"wait": 5}]}'), [
        {'wait': 5},
      ]);
      expect(() => parseSteps('- Enter'), throwsA(isA<ProbeError>()));
      expect(() => parseSteps('Enter'), throwsA(isA<ProbeError>()));
    });
  });

  group('compositor input', () {
    test('a chord presses its keys in order and releases them in reverse', () {
      expect(chordEvents('Super+Q'), [
        {'type': 'key', 'key': 'super', 'state': 'pressed'},
        {'type': 'key', 'key': 'q', 'state': 'pressed'},
        {'type': 'key', 'key': 'q', 'state': 'released'},
        {'type': 'key', 'key': 'super', 'state': 'released'},
      ]);
      expect(chordEvents('Arrow Down').first['key'], 'arrowdown');
      expect(() => chordEvents('+'), throwsA(isA<ProbeError>()));
    });

    test('client lines match in order', () {
      const log = ['down(1)', 'frame()', 'up(2)'];
      expect(firstUnmatched(log, ['down', 'up']), isNull);
      expect(firstUnmatched(log, ['up', 'down']), 'down');
      expect(firstUnmatched(log, ['frame', 'frame']), 'frame');
    });

    test('a touch goes down, slides and lifts', () {
      final tap = touchEvents(10, 20);
      expect(tap.down.single['phase'], 'down');
      expect(tap.rest.single['phase'], 'up');
      final drag = touchEvents(10, 20, toX: 110, toY: 20);
      expect(drag.rest.first, {
        'type': 'touch',
        'phase': 'motion',
        'x': 20.0,
        'y': 20.0,
      });
      expect(drag.rest[drag.rest.length - 2]['x'], 110);
      expect(drag.rest.last, {'type': 'touch', 'phase': 'up'});
    });

    test('a gamepad chord presses in order and releases in reverse', () {
      expect(gamepadChordEvents('leftShoulder+dpadLeft', pressed: true), [
        {'type': 'gamepad', 'button': 'leftShoulder', 'state': 'pressed'},
        {'type': 'gamepad', 'button': 'dpadLeft', 'state': 'pressed'},
      ]);
      expect(gamepadChordEvents('leftShoulder+dpadLeft', pressed: false), [
        {'type': 'gamepad', 'button': 'dpadLeft', 'state': 'released'},
        {'type': 'gamepad', 'button': 'leftShoulder', 'state': 'released'},
      ]);
      expect(
        () => gamepadChordEvents('+', pressed: true),
        throwsA(isA<ProbeError>()),
      );
    });

    test('typing shifts capitals and maps spaces', () {
      final keys = [
        for (final event in typingEvents('Ab 1'))
          if (event['state'] == 'pressed') event['key'],
      ];
      expect(keys, ['shift', 'a', 'b', 'space', '1']);
      expect(() => typingEvents('a.b'), throwsA(isA<ProbeError>()));
    });

    test('a click moves, presses and releases', () {
      expect(clickEvents(10, 20).map((event) => event['type']), [
        'motion',
        'button',
        'button',
      ]);
      expect(clickEvents(10, 20).first, {
        'type': 'motion',
        'x': 10.0,
        'y': 20.0,
      });
      expect(
        clickEvents(
          10,
          20,
          button: 'middle',
        ).skip(1).map((event) => event['button']),
        ['middle', 'middle'],
      );
    });
  });

  group('scenarios', () {
    File write(String content) {
      final directory = Directory.systemTemp.createTempSync('scenario');
      addTearDown(() => directory.deleteSync(recursive: true));
      return File(p.join(directory.path, 'example.yaml'))
        ..writeAsStringSync(content);
    }

    test('load with their defaults', () {
      final file = write('''
steps:
  - type: be
expect:
  - find: text=Beta
    visible: true
''');
      final scenario = Scenario.load(file.path);
      expect(scenario.name, 'example');
      expect(scenario.fixture, defaultFixture);
      expect(scenario.size, defaultHeadlessSize);
      expect(scenario.steps, [
        {'type': 'be'},
      ]);
      expect(scenario.expectations.single['visible'], isTrue);
      expect(
        scenario.goldenDirectory,
        p.join(file.parent.path, 'goldens', 'example'),
      );
    });

    test('read the settings of their instance', () {
      expect(Scenario.load(write('steps: []').path).settings, isEmpty);
      expect(
        Scenario.load(
          write('settings: {files: {showHidden: true}}').path,
        ).settings,
        {
          'files': {'showHidden': true},
        },
      );
      expect(
        () => Scenario.load(write('settings: 3').path),
        throwsA(isA<ProbeError>()),
      );
    });

    test('read their size and reject what is not a scenario', () {
      expect(Scenario.load(write('size: 800x600').path).size, (
        width: 800,
        height: 600,
      ));
      expect(
        () => Scenario.load(write('- a list').path),
        throwsA(isA<ProbeError>()),
      );
      expect(
        () => Scenario.load(write('steps: 3').path),
        throwsA(isA<ProbeError>()),
      );
      for (final size in ['big', '800x', '0x600', '800x600x2']) {
        expect(
          () => Scenario.load(write('size: $size').path),
          throwsA(isA<ProbeError>()),
          reason: size,
        );
      }
    });

    test('never run on an instance an explicit URL names', () async {
      // It would send its input there: refused before anything starts.
      final session = ProbeSession(
        url: Uri.parse('http://127.0.0.1:1/'),
        repositoryRoot: findRepositoryRoot(),
      );
      await expectLater(
        runScenario(session, Scenario.load(write('steps: []').path)),
        throwsA(
          isA<ProbeError>().having(
            (e) => e.message,
            'message',
            contains('--url'),
          ),
        ),
      );
    });

    test('run together, one that cannot start fails alone', () async {
      final session = ProbeSession(repositoryRoot: findRepositoryRoot());
      final missing = ['/nonexistent/a.yaml', '/nonexistent/b.yaml'];
      final report = await runScenarios(session, missing, jobs: 3);
      final reports = (report['scenarios']! as List)
          .cast<Map<String, Object?>>();
      expect(report['ok'], isFalse);
      expect(reports.map((report) => report['file']), missing);
      expect(
        reports.map((report) => report['error']),
        everyElement(contains('Cannot read the scenario')),
      );
    });

    test('that serve pages do so on ports of their own', () {
      // They run side by side: a shared port would be another one's server.
      final directory = p.join(findRepositoryRoot()!, 'extra/probe/scenarios');
      final owners = <String, String>{};
      for (final file in Directory(directory).listSync().whereType<File>()) {
        final ports = RegExp(
          r'\b187\d\d\b',
        ).allMatches(file.readAsStringSync()).map((match) => match[0]!).toSet();
        for (final port in ports) {
          expect(owners[port], isNull, reason: '$port in ${file.path}');
          owners[port] = file.path;
        }
      }
      expect(owners, isNotEmpty);
    });

    test('a failed report returns each difference once, then its sheets', () {
      final directory = Directory.systemTemp.createTempSync('report');
      addTearDown(() => directory.deleteSync(recursive: true));
      File write(String name) =>
          File(p.join(directory.path, name))..writeAsBytesSync([name.length]);
      write('a.png');
      write('a.diff.png');
      final sheet = write('sheet.png');
      final report = {
        'ok': false,
        'directory': directory.path,
        'animations': [sheet.path],
      };
      expect(scenarioFailureImages(report), hasLength(2));
      expect(scenarioFailureImages({...report, 'ok': true}), isEmpty);
    });

    test('the repository scenarios load', () {
      final directory = Directory(
        p.join(findRepositoryRoot()!, 'extra', 'probe', 'scenarios'),
      );
      final files = directory.listSync().whereType<File>().where(
        (file) => file.path.endsWith('.yaml'),
      );
      expect(files, isNotEmpty);
      for (final file in files) {
        expect(Scenario.load(file.path).steps, isNotEmpty, reason: file.path);
      }
    });
  });

  group('reference comparison', () {
    img.Image square(int red) =>
        img.Image(width: 10, height: 10)..clear(img.ColorRgb8(red, 0, 0));

    test('identical images do not differ', () {
      final comparison = compareImages(square(100), square(100));
      expect(comparison.sameSize, isTrue);
      expect(comparison.differing, 0);
    });

    test('counts the pixels beyond the channel threshold', () {
      final actual = square(100)
        ..setPixelRgb(0, 0, 200, 0, 0)
        ..setPixelRgb(1, 0, 100 + goldenChannelThreshold, 0, 0);
      final comparison = compareImages(square(100), actual);
      // The second pixel is within the threshold.
      expect(comparison.differing, 0.01);
      expect(comparison.diff!.getPixel(0, 0).r, 255);
    });

    test('different sizes never match', () {
      final comparison = compareImages(
        square(100),
        img.Image(width: 5, height: 10),
      );
      expect(comparison.sameSize, isFalse);
      expect(comparison.actualSize, '5x10');
    });
  });
}
