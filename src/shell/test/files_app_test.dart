import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/model/file_explorer_settings.dart';
import 'package:shell/file_explorer/provider/directory_listing.dart';
import 'package:shell/file_explorer/provider/file_explorer_settings.dart';
import 'package:shell/file_explorer/provider/file_opener.dart';
import 'package:shell/file_preview/model/file_preview.dart';
import 'package:shell/file_preview/provider/file_preview.dart';
import 'package:shell/files_app/model/files_layout.dart';
import 'package:shell/files_app/model/files_navigation.dart';
import 'package:shell/files_app/widget/files_app.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_state.serializable.dart';
import 'package:shell/window/model/persistent_window.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/persistent_window_state.dart';

const _windowId = PersistentWindowId('files');

FileEntry _folder(String path) => FileEntry(
  name: path.split('/').last,
  path: DirectoryPath(path),
  isDirectory: true,
  size: 0,
);

FileEntry _file(String path) => FileEntry(
  name: path.split('/').last,
  path: DirectoryPath(path),
  isDirectory: false,
  size: 3,
);

/// A small tree: `/t` holds two folders and a file, `/t/docs` a file.
final _tree = <String, List<FileEntry>>{
  '/': [_folder('/t')],
  '/t': [_folder('/t/docs'), _folder('/t/music'), _file('/t/notes.txt')],
  '/t/docs': [_file('/t/docs/report.txt')],
  '/t/music': [_file('/t/music/song.ogg')],
};

/// A Files tile held in memory, starting in [_initial].
class _FilesTile extends PersistentWindowState {
  @override
  PersistentWindow build(PersistentWindowId windowId) => PersistentWindow(
    windowId: windowId,
    properties: WindowProperties(appId: NativeApp.files.appId),
    nativeState: _initial,
    isNativeOpen: true,
  );
}

var _initial = const NativeState.files(path: '/t');

class _RecordingOpener extends FileOpener {
  static final opened = <String>[];

  @override
  Future<bool> openFile(DirectoryPath path) async {
    opened.add(path.path);
    return true;
  }
}

void main() {
  late ProviderContainer container;
  final focusNode = FocusNode();

  FilesNativeState state() =>
      container.read(persistentWindowStateProvider(_windowId)).nativeState!
          as FilesNativeState;

  Future<void> pumpApp(WidgetTester tester, {required double width}) async {
    tester.view
      ..physicalSize = Size(width, 700)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    _RecordingOpener.opened.clear();
    container = ProviderContainer(
      overrides: [
        persistentWindowStateProvider.overrideWith2((_) => _FilesTile()),
        fileExplorerSettingsProvider.overrideWithValue(
          const FileExplorerSettings(),
        ),
        fileOpenerProvider.overrideWith(_RecordingOpener.new),
        for (final MapEntry(:key, :value) in _tree.entries)
          directoryListingProvider(
            DirectoryPath(key),
          ).overrideWith((ref) async => value),
        for (final entries in _tree.values)
          for (final entry in entries)
            if (!entry.isDirectory)
              filePreviewProvider(entry.path).overrideWith(
                (ref) async =>
                    const FilePreview.text(content: 'hi', isTruncated: false),
              ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => FilesApp(
                windowId: _windowId,
                state:
                    ref
                            .watch(persistentWindowStateProvider(_windowId))
                            .nativeState!
                        as FilesNativeState,
                focusNode: focusNode,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() => _initial = const NativeState.files(path: '/t'));

  group('layout', () {
    test('follows the tile width', () {
      expect(filesLayoutFor(400), FilesLayout.narrow);
      expect(filesLayoutFor(599), FilesLayout.narrow);
      expect(filesLayoutFor(600), FilesLayout.medium);
      expect(filesLayoutFor(999), FilesLayout.medium);
      expect(filesLayoutFor(1000), FilesLayout.wide);
    });
  });

  testWidgets('a folder shown without a selection selects its first entry', (
    tester,
  ) async {
    await pumpApp(tester, width: 800);

    expect(state().selectedPath, '/t/docs');
    // The medium layout previews the selected folder as a mosaic.
    expect(find.text('report.txt'), findsOneWidget);
  });

  testWidgets('a folder is entered at once', (tester) async {
    await pumpApp(tester, width: 800);

    await tester.tap(find.text('music').first);
    await tester.pumpAndSettle();

    expect(state().path, '/t/music');
    expect(state().selectedPath, '/t/music/song.ogg');
  });

  testWidgets('a file is selected first, then opened', (tester) async {
    await pumpApp(tester, width: 800);

    await tester.tap(find.text('notes.txt'));
    await tester.pumpAndSettle();
    expect(state().selectedPath, '/t/notes.txt');
    expect(_RecordingOpener.opened, isEmpty);

    await tester.tap(find.text('notes.txt').first);
    await tester.pumpAndSettle();
    expect(_RecordingOpener.opened, ['/t/notes.txt']);
  });

  testWidgets('the narrow layout opens a file preview over the list', (
    tester,
  ) async {
    await pumpApp(tester, width: 400);
    expect(find.text('Open'), findsNothing);

    await tester.tap(find.text('notes.txt'));
    await tester.pumpAndSettle();

    expect(find.text('Open'), findsOneWidget);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(_RecordingOpener.opened, ['/t/notes.txt']);
  });

  testWidgets('the wide layout shows a sibling from the parent column', (
    tester,
  ) async {
    _initial = const NativeState.files(path: '/t/docs');
    await pumpApp(tester, width: 1200);

    // The parent column lists /t: docs (highlighted), music and notes.txt.
    await tester.tap(find.text('music'));
    await tester.pumpAndSettle();

    expect(state().path, '/t/music');
  });

  testWidgets('the keyboard moves the selection and the folder', (
    tester,
  ) async {
    await pumpApp(tester, width: 800);
    focusNode.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(state().selectedPath, '/t/music');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(state().path, '/t/music');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(state().path, '/t');
    expect(state().selectedPath, '/t/music');
  });

  testWidgets('entering a folder slides it in from the right', (tester) async {
    await pumpApp(tester, width: 800);

    await tester.tap(find.text('music').first);
    // The entered folder's listing arrives and its first entry is selected
    // during the slide: those rebuilds must not stop it.
    await tester.pump();
    await tester.pump();
    await tester.pump(filesSlideDuration ~/ 3);

    // The folder left is still on its way out, and the entered one on its way
    // in, right of where it lands.
    expect(find.text('notes.txt'), findsOneWidget);
    final sliding = tester.getTopLeft(find.text('song.ogg').first).dx;
    await tester.pumpAndSettle();
    expect(find.text('notes.txt'), findsNothing);
    final landed = tester.getTopLeft(find.text('song.ogg').first).dx;
    expect(sliding, greaterThan(landed + 10));
  });

  testWidgets('two keys in one frame both move the selection', (tester) async {
    await pumpApp(tester, width: 800);
    focusNode.requestFocus();
    await tester.pump();

    // No frame between them: the second key must not reuse the first one's
    // state.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();

    expect(state().selectedPath, '/t/notes.txt');
  });

  group('FilesNavigation', () {
    const start = FilesNativeState(path: '/a/b');

    test('going up selects the folder we left', () {
      final up = start.up();
      expect(up.path, '/a');
      expect(up.selectedPath, '/a/b');
    });

    test('the root has no parent', () {
      const root = FilesNativeState(path: '/');
      expect(root.up(), root);
    });

    test('slides by depth', () {
      expect(
        filesNavigationDirection('/a', '/a/b'),
        FilesNavigationDirection.forward,
      );
      expect(
        filesNavigationDirection('/a/b', '/a'),
        FilesNavigationDirection.backward,
      );
      expect(
        filesNavigationDirection('/a/b', '/a/c'),
        FilesNavigationDirection.none,
      );
    });
  });
}
