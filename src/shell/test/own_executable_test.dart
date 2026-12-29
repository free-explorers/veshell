import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shell/shared/util/own_executable.dart';

void main() {
  test('runs a command as an application, in a scope of its own', () {
    final command = asApplication(['xdg-open', '/a file']);
    expect(command.first, ownExecutable());
    expect(command[1], 'application');
    // The name the session's teardown stops (`veshell-session-stop`).
    expect(command[2], matches(r'^app-veshell-opened-[0-9a-f]{12}\.scope$'));
    expect(command.skip(3), ['xdg-open', '/a file']);
    expect(asApplication(['true'])[2], isNot(command[2]));
  });

  test('finds a program in the path', () {
    final directory = Directory.systemTemp.createTempSync('veshell-path-');
    addTearDown(() => directory.deleteSync(recursive: true));
    File(p.join(directory.path, 'tool')).createSync();
    final path = '/nowhere::${directory.path}';
    expect(isInstalled('tool', path: path), isTrue);
    expect(isInstalled('other', path: path), isFalse);
  });
}
