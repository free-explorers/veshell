import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/default_applications/model/mime_apps.dart';
import 'package:shell/default_applications/model/open_request.dart';
import 'package:shell/default_applications/provider/default_applications.dart';
import 'package:shell/files_app/files_application.dart';

void main() {
  group('mimeapps.list', () {
    const defaults = {'x/a': 'ours.desktop', 'x/b': 'ours.desktop'};

    test('a new file holds the defaults', () {
      expect(
        withDefaultApplications('', defaults),
        '[Default Applications]\nx/a=ours.desktop\nx/b=ours.desktop\n',
      );
    });

    test('only the given types change', () {
      const before =
          '# mine\n'
          '[Added Associations]\n'
          'x/a=kept.desktop\n'
          '\n'
          '[Default Applications]\n'
          'x/a=old.desktop\n'
          'x/other=other.desktop\n'
          '\n'
          '[Removed Associations]\n'
          'x/b=gone.desktop\n';
      final after = withDefaultApplications(before, defaults);

      expect(
        after,
        '# mine\n'
        '[Added Associations]\n'
        'x/a=kept.desktop\n'
        '\n'
        '[Default Applications]\n'
        'x/a=ours.desktop\n'
        'x/other=other.desktop\n'
        'x/b=ours.desktop\n'
        '\n'
        '[Removed Associations]\n'
        'x/b=gone.desktop\n',
      );
      expect(withDefaultApplications(after, defaults), after);
    });
  });

  group('the list other applications read', () {
    late Directory directory;
    late File file;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('veshell_mime_apps_');
      file = File('${directory.path}/config/veshell-mimeapps.list');
    });
    tearDown(() => directory.deleteSync(recursive: true));

    Future<void> write({String browser = 'veshell.browser'}) async {
      final container = ProviderContainer(
        overrides: [
          mimeAppsFileProvider.overrideWithValue(file),
          defaultApplicationIdProvider(
            DefaultApplication.webBrowser,
          ).overrideWithValue(browser),
          defaultApplicationIdProvider(
            DefaultApplication.fileManager,
          ).overrideWithValue('veshell.files'),
        ],
      )..listen(mimeAppsWriterProvider, (_, _) {});
      addTearDown(container.dispose);
      await container.read(mimeAppsWriterProvider.notifier).written;
    }

    test("is the user's choices", () async {
      await write(browser: 'firefox');

      expect(
        file.readAsStringSync(),
        allOf(
          contains('x-scheme-handler/https=firefox.desktop'),
          contains('inode/directory=veshell.files.desktop'),
        ),
      );
    });

    test('stays a link to a file kept elsewhere', () async {
      final kept = File('${directory.path}/dotfiles.list')
        ..writeAsStringSync('');
      file.parent.createSync();
      Link(file.path).createSync(kept.path);

      await write();

      expect(FileSystemEntity.isLinkSync(file.path), isTrue);
      expect(kept.readAsStringSync(), contains('veshell.browser.desktop'));
    });
  });

  test('each role has an application of the shell', () {
    expect(DefaultApplication.webBrowser.nativeId, 'veshell.browser');
    expect(DefaultApplication.fileManager.nativeId, 'veshell.files');
  });

  test('files selected in one folder open it once', () {
    final uris = [
      'file:///a/one',
      'file:///a/two',
      'file:///b/three',
      'file:///a/one',
    ];
    expect(
      OpenRequest.fromJson({
        'uris': uris,
        'select': true,
      }).targets.map((uri) => uri.path),
      ['/a/one', '/b/three'],
    );
    expect(OpenRequest.fromJson({'uris': uris}).targets, hasLength(3));
  });

  group('an address opens', () {
    test('in Web, for what it shows', () async {
      const web = BrowserApplication();
      Future<String?> url(String uri) async =>
          (await web.stateForUri(Uri.parse(uri)))?.url;

      expect(await url('https://a.org/b?c#d'), 'https://a.org/b?c#d');
      expect(await url('file:///tmp/a%20b.html'), 'file:///tmp/a%20b.html');
      expect(await url('javascript:alert(1)'), isNull);
      expect(await url('file://host/a.html'), isNull);
      expect(await url('https:'), isNull);
    });

    test('in Files, a folder or the file in its folder', () async {
      const files = FilesApplication();
      final directory = Directory.systemTemp.createTempSync('veshell files ');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/a b')..createSync();

      final folder = await files.stateForUri(directory.uri);
      expect(folder?.path, directory.path);
      expect(folder?.selectedPath, isNull);

      final shown = await files.stateForUri(file.uri);
      expect(shown?.path, directory.path);
      expect(shown?.selectedPath, file.path);

      final selected = await files.stateForUri(directory.uri, select: true);
      expect(selected?.path, directory.parent.path);
      expect(selected?.selectedPath, directory.path);

      expect(await files.stateForUri(Uri.parse('https://a.org')), isNull);
    });
  });
}
