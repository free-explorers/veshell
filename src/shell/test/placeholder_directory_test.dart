import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shell/native_app/widget/directory_input.dart';

void main() {
  late Directory home;
  setUp(() {
    home = Directory.systemTemp.createTempSync('placeholder_directory');
    Directory(p.join(home.path, 'Documents')).createSync();
  });
  tearDown(() => home.deleteSync(recursive: true));

  test('a folder from the root or from ~, when it is there', () {
    final documents = p.join(home.path, 'Documents');
    expect(placeholderDirectory(documents), documents);
    expect(placeholderDirectory(' $documents/ '), documents);
    expect(placeholderDirectory('~', homeDirectory: home.path), home.path);
    expect(
      placeholderDirectory('~/Documents', homeDirectory: home.path),
      documents,
    );
  });

  test('nothing for a folder that is not there, or a relative path', () {
    expect(placeholderDirectory(p.join(home.path, 'Missing')), isNull);
    expect(placeholderDirectory('Documents', homeDirectory: home.path), isNull);
    expect(placeholderDirectory(''), isNull);
    final file = File(p.join(home.path, 'file'))..createSync();
    expect(placeholderDirectory(file.path), isNull);
  });
}
