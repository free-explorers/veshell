import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/model/file_explorer_settings.dart';
import 'package:shell/file_explorer/model/file_operation_runner.dart';
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/directory_listing.dart';
import 'package:shell/file_explorer/provider/file_explorer_settings.dart';
import 'package:shell/file_explorer/provider/file_opener.dart';
import 'package:shell/file_explorer/provider/files_places.dart';
import 'package:shell/file_explorer/widget/file_entry_icon.dart';
import 'package:shell/file_explorer/widget/files_drag.dart';
import 'package:shell/file_preview/model/file_preview.dart';
import 'package:shell/file_preview/provider/file_preview.dart';
import 'package:shell/files_app/files_application.dart';
import 'package:shell/files_app/model/files_layout.dart';
import 'package:shell/files_app/model/files_navigation.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/files_app/provider/files_clipboard.dart';
import 'package:shell/files_app/provider/files_tasks.dart';
import 'package:shell/files_app/widget/files_app.dart';
import 'package:shell/files_app/widget/files_panes.dart';
import 'package:shell/files_app/widget/files_split.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/widget/window_placeholder.dart';
import 'package:shell/workspace/widget/tile_face.dart';

const _windowId = ApplicationTileId('files');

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
Map<String, List<FileEntry>> _initialTree() => {
  '/': [_folder('/t')],
  '/t': [_folder('/t/docs'), _folder('/t/music'), _file('/t/notes.txt')],
  '/t/docs': [_file('/t/docs/report.txt')],
  '/t/music': [_file('/t/music/song.ogg')],
  // Listed once a test creates it in `/t`.
  '/t/Untitled folder': [],
  _trash: [_file('$_trash/old.txt'), _file('$_trash/older.txt')],
  // A trashed folder, opened by a test.
  '$_trash/dir': [_file('$_trash/dir/inner.txt')],
};

const _trash = '/home/me/.local/share/Trash/files';

/// The listings the tile sees; an operation the fake service runs changes
/// them.
Map<String, List<FileEntry>> _tree = _initialTree();

const _roots = [
  FilesPlace(path: '/', name: '/', kind: FilesPlaceKind.root),
  FilesPlace(path: '/t', name: 'Home', kind: FilesPlaceKind.home),
  FilesPlace(path: '/trash/files', name: 'Trash', kind: FilesPlaceKind.trash),
];

const List<FilesPlace> _places = [
  ..._roots,
  FilesPlace(path: '/t/music', name: 'music', kind: FilesPlaceKind.music),
];

/// A finished job.
class _DoneJob implements FileOperationJob {
  _DoneJob(this.result);

  @override
  final Future<FileOperationResult> result;

  @override
  Stream<FileProgress> get progress => const Stream.empty();

  @override
  void cancel() {}
}

/// Records the operations instead of running them; a new folder appears in
/// the listing.
class _FakeOperations {
  final requests = <FileOperationRequest>[];
  List<FileConflict> conflicts = <FileConflict>[];

  /// Holds the operations under way until it completes.
  Completer<void>? hold;

  FileOperationService get service => FileOperationService(
    run: (request) {
      requests.add(request);
      final changes = <FileChange>[
        if (request case FileCreateFolderRequest(:final directory, :final name))
          FileCreated('$directory/$name'),
        if (request case FileTransferRequest(
          kind: FileTransferKind.move,
          :final sources,
          :final destination,
        ))
          for (final source in sources)
            FileMoved(
              from: source,
              to: '$destination/${source.split('/').last}',
            ),
        if (request case FileRenameRequest(:final path, :final name))
          FileMoved(
            from: path,
            to: '${path.substring(0, path.lastIndexOf('/'))}/$name',
          ),
        if (request case FileTrashRequest(:final paths))
          for (final path in paths)
            FileTrashed(
              TrashedFile(
                originalPath: path,
                filesPath: '/trash/files/$path',
                infoPath: '/trash/info/$path',
              ),
            ),
      ];
      for (final change in changes) {
        if (change case FileCreated(:final path)) {
          _tree['/t'] = [..._tree['/t']!, _folder(path)];
        }
      }
      final held = hold?.future ?? Future<void>.value();
      return _DoneJob(held.then((_) => FileOperationResult(changes: changes)));
    },
    findConflicts: (request) async => conflicts,
  );
}

class _FakeClipboard extends FilesClipboard {
  static ClipboardFiles? content;
  static final written = <ClipboardFiles>[];

  @override
  Future<void> write(List<String> paths, {required bool cut}) async {
    written.add((paths: paths, cut: cut));
    content = (paths: paths, cut: cut);
  }

  @override
  Future<ClipboardFiles?> read() async => content;
}

/// A Files tile held in memory, starting in [_initial].
class _FilesTile extends ApplicationTileState {
  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: FilesApplication.id),
    source: TileSource.native(state: _initial, isOpen: true),
  );
}

var _initial = const FilesNativeState(path: '/t');

class _RecordingOpener extends FileOpener {
  static final opened = <String>[];

  @override
  Future<bool> openFile(DirectoryPath path, {String? from}) async {
    opened.add(path.path);
    return true;
  }
}

/// The previews of some files; any other shows a line of text.
var _previews = <String, FilePreview>{};

void main() {
  late ProviderContainer container;
  late _FakeOperations operations;
  final notified = <String>[];
  final focusNode = FocusNode();

  FilesNativeState state() =>
      container.read(applicationTileStateProvider(_windowId)).native!.state
          as FilesNativeState;

  Future<void> pumpApp(
    WidgetTester tester, {
    required double width,
    bool face = false,
  }) async {
    tester.view
      ..physicalSize = Size(width, 700)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    _RecordingOpener.opened.clear();
    operations = _FakeOperations();
    notified.clear();
    _FakeClipboard.content = null;
    _FakeClipboard.written.clear();
    container = ProviderContainer(
      overrides: [
        fileOperationServiceProvider.overrideWithValue(operations.service),
        filesTaskNotifyProvider.overrideWithValue(
          (windowId, summary) => notified.add(summary),
        ),
        filesClipboardProvider.overrideWith(_FakeClipboard.new),
        applicationTileStateProvider.overrideWith2((_) => _FilesTile()),
        fileExplorerSettingsProvider.overrideWithValue(
          const FileExplorerSettings(),
        ),
        fileOpenerProvider.overrideWith(_RecordingOpener.new),
        // `/t` stands for the home; the places are read from no file.
        filesPlacesProvider.overrideWith((ref) async => _places),
        filesRootsProvider.overrideWithValue(_roots),
        filesPlacesLevelProvider.overrideWithValue(_roots),
        for (final key in _tree.keys)
          directoryListingProvider(
            DirectoryPath(key),
          ).overrideWith((ref) async => _tree[key]!),
        for (final entries in _tree.values)
          for (final entry in entries)
            if (!entry.isDirectory)
              // No helper runs: the files are made up.
              fileThumbnailProvider(
                entry.path,
              ).overrideWith((ref) async => null),
        for (final entries in _tree.values)
          for (final entry in entries)
            if (!entry.isDirectory)
              filePreviewProvider(entry.path).overrideWith(
                (ref) => Stream.value(
                  _previews[entry.path.path] ??
                      const FilePreview.text(content: 'hi', isTruncated: false),
                ),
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
              builder: (context, ref, _) => face
                  ? TileFace(
                      window: ref.watch(
                        applicationTileStateProvider(_windowId),
                      ),
                      layoutSize: Size(width, 700),
                      windowSize: Size(width, 700),
                    )
                  : FilesApp(
                      windowId: _windowId,
                      state:
                          ref
                                  .watch(
                                    applicationTileStateProvider(_windowId),
                                  )
                                  .native!
                                  .state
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

  setUp(() {
    // An entry already picked, as after a click: arriving in a folder
    // selects nothing (see its own test).
    _initial = const FilesNativeState(path: '/t', selectedPath: '/t/docs');
    _tree = _initialTree();
    _previews = {};
  });

  Future<void> focus(WidgetTester tester) async {
    focusNode.requestFocus();
    await tester.pump();
  }

  Future<void> chord(
    WidgetTester tester,
    LogicalKeyboardKey modifier,
    LogicalKeyboardKey key, {
    LogicalKeyboardKey? second,
    bool settle = true,
  }) async {
    await tester.sendKeyDownEvent(modifier);
    if (second != null) {
      await tester.sendKeyDownEvent(second);
    }
    await tester.sendKeyEvent(key);
    if (second != null) {
      await tester.sendKeyUpEvent(second);
    }
    await tester.sendKeyUpEvent(modifier);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      // A text field's cursor blinks for ever: frames, not a settle.
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
  }

  group('file operations', () {
    testWidgets('copy and paste go through the shared clipboard', (
      tester,
    ) async {
      await pumpApp(tester, width: 800);
      await focus(tester);

      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyC,
      );
      expect(_FakeClipboard.written.single.paths, ['/t/docs']);
      expect(_FakeClipboard.written.single.cut, isFalse);

      // Ctrl+Insert copies too, Ctrl+X cuts.
      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.insert,
      );
      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyX,
      );
      expect(_FakeClipboard.written.map((files) => files.cut), [
        false,
        false,
        true,
      ]);

      // Shift+Insert pastes: a cut moves.
      await chord(
        tester,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.insert,
      );
      final paste = operations.requests.single as FileTransferRequest;
      expect(paste.kind, FileTransferKind.move);
      expect(paste.sources, ['/t/docs']);
      expect(paste.destination, '/t');
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('a cut is pasted once, then copies from where it landed', (
      tester,
    ) async {
      await pumpApp(tester, width: 800);
      await focus(tester);
      _FakeClipboard.content = (paths: ['/x/a.txt'], cut: true);

      await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
      expect(
        (operations.requests.single as FileTransferRequest).kind,
        FileTransferKind.move,
      );
      expect(_FakeClipboard.content?.paths, ['/t/a.txt']);
      expect(_FakeClipboard.content?.cut, isFalse);
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('a paste asks how to resolve a name taken', (tester) async {
      await pumpApp(tester, width: 800);
      await focus(tester);
      _FakeClipboard.content = (paths: ['/x/notes.txt'], cut: false);
      operations.conflicts = [
        const FileConflict(
          source: '/x/notes.txt',
          existing: '/t/notes.txt',
          isDirectory: false,
        ),
      ];

      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyV,
      );
      expect(find.text('“notes.txt” already exists here'), findsOneWidget);
      expect(operations.requests, isEmpty);

      await tester.tap(find.text('Replace'));
      await tester.pumpAndSettle();
      final paste = operations.requests.single as FileTransferRequest;
      expect(paste.resolutions, {
        '/x/notes.txt': FileConflictResolution.replace,
      });
      expect(find.text('1 item copied'), findsOneWidget);
      // The done row leaves by itself.
      await tester.pump(filesTaskDoneDuration);
      await tester.pumpAndSettle();
      expect(find.text('1 item copied'), findsNothing);
    });

    testWidgets('Delete trashes the selection, Ctrl+Z brings it back', (
      tester,
    ) async {
      await pumpApp(tester, width: 800);
      await focus(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      final trash = operations.requests.single as FileTrashRequest;
      expect(trash.paths, ['/t/docs']);
      // Nothing else is selected in its place.
      expect(state().selectedPath, isNull);
      expect(find.text('1 item moved to the trash'), findsOneWidget);
      // Told outside the tile too, when it is out of view.
      expect(notified, ['1 item moved to the trash']);

      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
      );
      final undo = operations.requests.last as FileUndoRequest;
      expect((undo.changes.single as FileTrashed).item.originalPath, '/t/docs');
      // An undo is spent once.
      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
      );
      expect(operations.requests, hasLength(2));
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('extra modifiers keep a shortcut: Shift+Delete trashes, '
        'Ctrl+Shift+Z undoes', (tester) async {
      await pumpApp(tester, width: 800);
      await focus(tester);

      await chord(
        tester,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.delete,
      );
      expect(operations.requests.single, isA<FileTrashRequest>());

      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
        second: LogicalKeyboardKey.shiftLeft,
      );
      expect(operations.requests.last, isA<FileUndoRequest>());
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('only the last operation keeps its row and its undo', (
      tester,
    ) async {
      await pumpApp(tester, width: 800);
      await focus(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      // The list's row, not the folder's grid in the preview.
      await tester.tap(find.text('notes.txt').first);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();

      expect(operations.requests, hasLength(2));
      expect(find.text('1 item moved to the trash'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('Ctrl and Shift pick several entries', (tester) async {
      await pumpApp(tester, width: 800);
      await focus(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(find.text('notes.txt'));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('2 items selected'), findsOneWidget);

      // Shift+Up extends from the last pick.
      await chord(
        tester,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.arrowUp,
      );
      expect(find.text('2 items selected'), findsOneWidget);
      await chord(
        tester,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.arrowUp,
      );
      expect(find.text('3 items selected'), findsOneWidget);

      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyC,
      );
      expect(_FakeClipboard.written.single.paths, [
        '/t/docs',
        '/t/music',
        '/t/notes.txt',
      ]);

      // Escape drops the picks, a plain Ctrl+A takes them all again.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.textContaining('items selected'), findsNothing);
      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyA,
      );
      expect(find.text('3 items selected'), findsOneWidget);
      // The copy's notice goes.
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('a new folder is named in place', (tester) async {
      await pumpApp(tester, width: 800);
      await focus(tester);

      await chord(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyN,
        second: LogicalKeyboardKey.shiftLeft,
        settle: false,
      );
      final create = operations.requests.single as FileCreateFolderRequest;
      expect(create.name, 'Untitled folder');
      expect(state().selectedPath, '/t/Untitled folder');

      // The name field has the focus, with the name selected.
      await tester.enterText(find.byType(TextField), 'Photos');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      final rename = operations.requests.last as FileRenameRequest;
      expect(rename.path, '/t/Untitled folder');
      expect(rename.name, 'Photos');
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('Enter in the name field renames', (tester) async {
      await pumpApp(tester, width: 800);
      await focus(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(TextField), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'docs 2');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final rename = operations.requests.single as FileRenameRequest;
      expect(rename.path, '/t/docs');
      expect(rename.name, 'docs 2');
    });

    testWidgets('a click in the name field keeps editing it', (tester) async {
      await pumpApp(tester, width: 800);
      await focus(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      await tester.tap(find.byType(TextField), kind: PointerDeviceKind.mouse);
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(TextField), findsOneWidget);
      expect(operations.requests, isEmpty);

      // A click on another entry ends the edit, and does nothing else.
      await tester.tap(find.text('music'), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('docs'), findsWidgets);
      expect(_RecordingOpener.opened, isEmpty);
    });

    testWidgets('going up from the home lists the places', (tester) async {
      await pumpApp(tester, width: 1200);
      // The parent column of the home lists the places, the home picked.
      expect(find.text('Trash'), findsOneWidget);
      expect(find.text('Home'), findsWidgets);

      await focus(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      // The keyboard keeps its place, on the home it left.
      expect(
        state(),
        const FilesNativeState(path: filesPlacesPath, selectedPath: '/t'),
      );
      expect(find.text('Places'), findsWidgets);

      // The places are only gone to: no up, no operation on them.
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(
        state(),
        const FilesNativeState(path: filesPlacesPath, selectedPath: '/t'),
      );
      expect(operations.requests, isEmpty);
    });

    testWidgets("a place's folder has its own icon", (tester) async {
      await pumpApp(tester, width: 800);
      await tester.pumpAndSettle();
      final icon = tester.widget<FileKindIcon>(
        find.descendant(
          of: find
              .ancestor(of: find.text('music'), matching: find.byType(Row))
              .first,
          matching: find.byType(FileKindIcon),
        ),
      );
      expect(icon.icon, MdiIcons.folderMusic);
    });

    testWidgets('a long press starts the selection mode', (tester) async {
      await pumpApp(tester, width: 800);

      await tester.longPress(find.text('music'));
      await tester.pumpAndSettle();
      expect(find.text('1 item selected'), findsOneWidget);
      expect(find.byType(Checkbox), findsNWidgets(3));
      // Still in the folder: a tap now picks rather than enters.
      await tester.tap(find.text('docs'));
      await tester.pumpAndSettle();
      expect(state().path, '/t');
      // The bar counts them, and so does the preview pane.
      expect(find.text('2 items selected'), findsWidgets);

      await tester.tap(find.byTooltip('Move to trash'));
      await tester.pumpAndSettle();
      expect((operations.requests.single as FileTrashRequest).paths, [
        '/t/docs',
        '/t/music',
      ]);
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('the mode ends with its last pick, or on close', (
      tester,
    ) async {
      await pumpApp(tester, width: 800);

      await tester.longPress(find.text('music').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('music').first);
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);

      await tester.longPress(find.text('music').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);
    });

    Future<TestGesture> dragWithMouse(
      WidgetTester tester,
      String from,
      String to,
    ) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.text(from)),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, 8));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.text(to).first));
      await tester.pump();
      return gesture;
    }

    testWidgets('a drop on a folder moves the entry into it', (tester) async {
      await pumpApp(tester, width: 800);

      final gesture = await dragWithMouse(tester, 'notes.txt', 'docs');
      await gesture.up();
      await tester.pumpAndSettle();

      final move = operations.requests.single as FileTransferRequest;
      expect(move.kind, FileTransferKind.move);
      expect(move.sources, ['/t/notes.txt']);
      expect(move.destination, '/t/docs');
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('Ctrl makes a drop copy, and a folder never takes itself', (
      tester,
    ) async {
      await pumpApp(tester, width: 800);

      final onItself = await dragWithMouse(tester, 'music', 'music');
      await onItself.up();
      await tester.pumpAndSettle();
      expect(operations.requests, isEmpty);

      final gesture = await dragWithMouse(tester, 'notes.txt', 'music');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await gesture.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(
        (operations.requests.single as FileTransferRequest).kind,
        FileTransferKind.copy,
      );
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('a drag held over a folder opens it', (tester) async {
      await pumpApp(tester, width: 800);

      final gesture = await dragWithMouse(tester, 'notes.txt', 'music');
      await tester.pump(filesSpringLoadDelay);
      await tester.pumpAndSettle();
      expect(state().path, '/t/music');

      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('a right click opens the menu of the entries', (tester) async {
      await pumpApp(tester, width: 800);

      await tester.tap(find.text('music'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      // The entry clicked becomes the selection, without entering it.
      expect(state().path, '/t');
      expect(state().selectedPath, '/t/music');

      await tester.tap(find.text('Move to trash'));
      await tester.pumpAndSettle();
      expect((operations.requests.single as FileTrashRequest).paths, [
        '/t/music',
      ]);
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('a click in the columns only closes the menu', (tester) async {
      await pumpApp(tester, width: 800);

      await tester.tap(find.text('music'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('Move to trash'), findsOneWidget);

      // Above the menu, which opens down from the entry and covers the
      // entries below it.
      await tester.tap(find.text('docs').first);
      await tester.pumpAndSettle();
      expect(find.text('Move to trash'), findsNothing);
      expect(state().selectedPath, '/t/music');
      // The copy's notice goes.
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets("a right click in the parent column opens its entry's menu", (
      tester,
    ) async {
      _initial = const FilesNativeState(
        path: '/t/docs',
        selectedPath: '/t/docs/report.txt',
      );
      await pumpApp(tester, width: 1200);

      final selected = state().selectedPath;
      await tester.tap(find.text('music'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      // The menu is for that entry, where it is: nothing moves.
      expect(state().path, '/t/docs');
      expect(state().selectedPath, selected);
      // The shortcuts are the selection's, not this entry's.
      expect(find.text('Del'), findsNothing);

      await tester.tap(find.text('Move to trash'));
      await tester.pumpAndSettle();
      expect((operations.requests.single as FileTrashRequest).paths, [
        '/t/music',
      ]);
      expect(state().path, '/t/docs');
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('trashing the folder shown from the parent column leaves it', (
      tester,
    ) async {
      _initial = const FilesNativeState(
        path: '/t/docs',
        selectedPath: '/t/docs/report.txt',
      );
      await pumpApp(tester, width: 1200);

      // The parent column's row, not the breadcrumb's crumb.
      await tester.tap(find.text('docs').last, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move to trash'));
      await tester.pumpAndSettle();

      expect((operations.requests.single as FileTrashRequest).paths, [
        '/t/docs',
      ]);
      expect(state().path, '/t');
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('renaming the folder shown from the parent column follows it', (
      tester,
    ) async {
      _initial = const FilesNativeState(
        path: '/t/docs',
        selectedPath: '/t/docs/report.txt',
      );
      // Listed once renamed.
      _tree['/t/papers'] = [_file('/t/papers/report.txt')];
      await pumpApp(tester, width: 1200);

      // The parent column's row, not the breadcrumb's crumb.
      await tester.tap(find.text('docs').last, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(TextField), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'papers');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final rename = operations.requests.single as FileRenameRequest;
      expect(rename.path, '/t/docs');
      expect(rename.name, 'papers');
      expect(state().path, '/t/papers');
      await tester.pump(filesTaskDoneDuration);
    });
  });

  group('layout', () {
    test('follows the tile width', () {
      expect(filesLayoutFor(400), FilesLayout.narrow);
      expect(filesLayoutFor(599), FilesLayout.narrow);
      expect(filesLayoutFor(600), FilesLayout.medium);
      expect(filesLayoutFor(999), FilesLayout.medium);
      expect(filesLayoutFor(1000), FilesLayout.wide);
    });

    test("keeps both sides of the split usable", () {
      // Half by default.
      expect(FilesSplit.previewWidth(800, null, minStartWidth: 240), 400);
      // A drag never squeezes either side below its least width.
      expect(FilesSplit.previewWidth(800, 0.95, minStartWidth: 240), 560);
      expect(
        FilesSplit.previewWidth(800, 0.05, minStartWidth: 240),
        filesPreviewMinWidth,
      );
    });

    testWidgets('the preview divider drags, and a double click resets it', (
      tester,
    ) async {
      await pumpApp(tester, width: 800);
      final handle = find.byKey(const ValueKey('files-split-handle'));
      // The preview takes half the tile by default.
      expect(tester.getCenter(handle).dx, closeTo(400, 1));

      // The divider follows the pointer, step by step, from where it was
      // pressed; the tile is written to once, as the drag ends.
      final gesture = await tester.startGesture(tester.getCenter(handle));
      for (var step = 1; step <= 6; step++) {
        await gesture.moveBy(const Offset(-20, 0));
        await tester.pump();
        expect(tester.getCenter(handle).dx, closeTo(400 - 20.0 * step, 1));
      }
      expect(state().previewFraction, isNull);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state().previewFraction! * 800, closeTo(520, 1));
      expect(tester.getCenter(handle).dx, closeTo(280, 1));

      await tester.tap(handle);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(handle);
      await tester.pumpAndSettle();
      expect(state().previewFraction, isNull);
      expect(tester.getCenter(handle).dx, closeTo(400, 1));
    });
  });

  testWidgets("a tile's face shows the open application, not a placeholder", (
    tester,
  ) async {
    await pumpApp(tester, width: 800, face: true);
    // Grabbed or left behind as it is removed, the tile keeps its content.
    expect(find.byType(FilesApp), findsOneWidget);
    expect(find.text('music'), findsOneWidget);
    expect(find.byType(WindowPlaceholder), findsNothing);
  });

  testWidgets('a selected folder is previewed by its first file', (
    tester,
  ) async {
    await pumpApp(tester, width: 800);

    expect(state().selectedPath, '/t/docs');
    expect(find.text('report.txt'), findsOneWidget);
    expect(find.text('hi'), findsOneWidget);
    // Nowhere else to go with a single file.
    expect(find.byTooltip('Next'), findsNothing);
  });

  testWidgets("a folder's files are gone through, its folders left out", (
    tester,
  ) async {
    _tree['/t/docs'] = [
      _folder('/t/docs/inner'),
      for (final name in ['a', 'b', 'c']) _file('/t/docs/$name.txt'),
    ];
    _previews = {
      for (final name in ['a', 'b', 'c'])
        '/t/docs/$name.txt': FilePreview.text(
          content: 'content $name',
          isTruncated: false,
        ),
    };
    await pumpApp(tester, width: 800);
    expect(find.text('content a'), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('inner'), findsNothing);

    await tester.tap(find.byTooltip('Next'));
    await tester.pumpAndSettle();
    expect(find.text('content b'), findsOneWidget);

    // A thumbnail shows its file.
    await tester.tap(find.byTooltip('c.txt'));
    await tester.pumpAndSettle();
    expect(find.text('content c'), findsOneWidget);
    expect(find.text('3 / 3'), findsOneWidget);

    // Looking through them neither selects nor navigates.
    expect(state().path, '/t');
    expect(state().selectedPath, '/t/docs');
  });

  testWidgets('a wheel scrolls the strip of thumbnails', (tester) async {
    _tree['/t/docs'] = [for (var i = 10; i < 50; i++) _file('/t/docs/$i.txt')];
    await pumpApp(tester, width: 800);
    final first = find.byTooltip('10.txt');
    final before = tester.getTopLeft(first).dx;
    final pointer = TestPointer(1, PointerDeviceKind.mouse)
      ..hover(tester.getCenter(first));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 50)));
    await tester.pump();
    expect(tester.getTopLeft(first).dx, before - 50);
  });

  testWidgets('a folder of folders is told by its count', (tester) async {
    _tree['/t/docs'] = [_folder('/t/docs/inner')];
    await pumpApp(tester, width: 800);
    expect(find.text('1 item'), findsOneWidget);
    expect(find.text('inner'), findsNothing);
  });

  testWidgets('a folder is entered at once, nothing selected, and previewed', (
    tester,
  ) async {
    await pumpApp(tester, width: 800);

    await tester.tap(find.text('music').first);
    await tester.pumpAndSettle();

    expect(state().path, '/t/music');
    // No entry is picked for the user: the preview shows the folder entered,
    // its file listed beside it and shown in the preview.
    expect(state().selectedPath, isNull);
    expect(find.text('song.ogg'), findsNWidgets(2));

    // The keyboard starts from the first entry.
    focusNode.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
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

  testWidgets("the preview's header acts on the entry previewed", (
    tester,
  ) async {
    await pumpApp(tester, width: 800);
    // /t/docs is selected: its actions, all in view, and the pencil by its
    // name.
    for (final label in ['Rename', 'Cut', 'Copy', 'Move to trash']) {
      expect(find.byTooltip(label), findsOneWidget, reason: label);
    }

    await tester.tap(find.byTooltip('Cut'));
    await tester.pump();
    expect(_FakeClipboard.written.single.paths, ['/t/docs']);
    expect(_FakeClipboard.written.single.cut, isTrue);

    await tester.tap(find.byTooltip('Move to trash'));
    await tester.pumpAndSettle();
    final trash = operations.requests.single as FileTrashRequest;
    expect(trash.paths, ['/t/docs']);
    await tester.pump(filesTaskDoneDuration);
    await tester.pumpAndSettle();
  });

  testWidgets('entries being trashed are dimmed until they go', (tester) async {
    await pumpApp(tester, width: 800);
    final hold = operations.hold = Completer<void>();
    double opacityOf(String name) => tester
        .widget<AnimatedOpacity>(
          find
              .ancestor(
                of: find.text(name).first,
                matching: find.byType(AnimatedOpacity),
              )
              .first,
        )
        .opacity;

    await tester.tap(find.byTooltip('Move to trash'));
    // The bar's progress turns while it runs: no settling.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(opacityOf('docs'), lessThan(1));
    expect(opacityOf('notes.txt'), 1);

    // Done (and, here, still listed, as after a failure): back as it was.
    hold.complete();
    await tester.pumpAndSettle();
    expect(opacityOf('docs'), 1);
    await tester.pump(filesTaskDoneDuration);
    await tester.pumpAndSettle();
  });

  testWidgets("the header's pencil names the entry in the header", (
    tester,
  ) async {
    await pumpApp(tester, width: 800);
    await tester.tap(find.byTooltip('Rename'));
    await tester.pumpAndSettle();
    // The title became a field holding the name; the list's row did not.
    // The preview's text is an EditableText too: selectable, never edited.
    final field = find.byWidgetPredicate(
      (widget) => widget is EditableText && !widget.readOnly,
    );
    expect(field, findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, 'docs');
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Text && widget.data == 'docs',
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Rename'), findsNothing);

    await tester.enterText(field, 'papers');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final rename = operations.requests.single as FileRenameRequest;
    expect((rename.path, rename.name), ('/t/docs', 'papers'));
    expect(field, findsNothing);
  });

  testWidgets('a copy or a cut is told in the bar, ready to paste', (
    tester,
  ) async {
    await pumpApp(tester, width: 800);
    await focus(tester);
    await chord(
      tester,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.keyC,
    );
    await tester.pumpAndSettle();
    expect(find.text('1 item copied, ready to paste'), findsOneWidget);

    await tester.tap(find.byTooltip('Cut'));
    await tester.pumpAndSettle();
    expect(find.text('1 item copied, ready to paste'), findsNothing);
    expect(find.text('1 item cut, ready to paste'), findsOneWidget);

    // Its Paste pastes into the folder shown, and the notice gives way.
    await tester.tap(find.text('Paste'));
    await tester.pumpAndSettle();
    final paste = operations.requests.single as FileTransferRequest;
    expect((paste.kind, paste.destination), (FileTransferKind.move, '/t'));
    expect(find.text('1 item cut, ready to paste'), findsNothing);
    await tester.pump(filesTaskDoneDuration);
    await tester.pumpAndSettle();

    // Left alone, it goes after a moment.
    await tester.tap(find.byTooltip('Copy'));
    await tester.pumpAndSettle();
    expect(find.text('1 item copied, ready to paste'), findsOneWidget);
    await tester.pump(filesTaskDoneDuration);
    await tester.pumpAndSettle();
    expect(find.text('1 item copied, ready to paste'), findsNothing);
  });

  testWidgets('a narrow header folds its actions into a menu', (tester) async {
    await pumpApp(tester, width: 360);
    await tester.tap(find.text('notes.txt'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Copy'), findsNothing);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(_FakeClipboard.written.single.paths, ['/t/notes.txt']);
    expect(_FakeClipboard.written.single.cut, isFalse);
    // The copy's notice goes.
    await tester.pump(filesTaskDoneDuration);
  });

  testWidgets('the wide layout shows a sibling from the parent column', (
    tester,
  ) async {
    _initial = const FilesNativeState(
      path: '/t/docs',
      selectedPath: '/t/docs/report.txt',
    );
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

    // Entered from the keyboard, a folder selects its first entry, for the
    // keyboard to go on.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(state().path, '/t/music');
    expect(state().selectedPath, '/t/music/song.ogg');

    // Up from the keyboard keeps its place, on the folder left.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(state().path, '/t');
    expect(state().selectedPath, '/t/music');
  });

  testWidgets("a Super chord is left to the shell's hotkeys", (tester) async {
    await pumpApp(tester, width: 800);
    await focus(tester);
    final before = state();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    for (final key in [
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.delete,
    ]) {
      expect(await tester.sendKeyEvent(key), isFalse, reason: key.keyLabel);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();

    expect(state(), before);
    expect(operations.requests, isEmpty);
  });

  testWidgets('Space plays and pauses the song previewed', (tester) async {
    final commands = <String>[];
    const channel = MethodChannel('platform', JSONMethodCodec());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      final arguments = call.arguments as Map;
      switch (call.method) {
        case 'media_player_open':
          commands.add('open');
          return {'playerId': 1, 'textureId': 2};
        case 'media_player_command':
          commands.add(arguments['command'] as String);
        case 'media_player_state':
          return {'positionMs': 0, 'isPlaying': commands.last == 'play'};
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    _initial = const FilesNativeState(
      path: '/t/music',
      selectedPath: '/t/music/song.ogg',
    );
    _previews = {
      '/t/music/song.ogg': const FilePreview.media(
        path: '/t/music/song.ogg',
        name: 'song.ogg',
        isVideo: false,
      ),
    };
    await pumpApp(tester, width: 800);
    await focus(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(commands, ['open', 'play']);
    expect(find.byTooltip('Pause'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(commands, ['open', 'play', 'pause']);
    expect(find.byTooltip('Play'), findsOneWidget);

    // The player goes with the preview.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Space without a song or a video does nothing', (tester) async {
    await pumpApp(tester, width: 800);
    await focus(tester);
    final result = await tester.sendKeyEvent(LogicalKeyboardKey.space);
    // Left to whatever is above the app.
    expect(result, isFalse);
  });

  testWidgets('the up button selects nothing: the parent previews itself', (
    tester,
  ) async {
    _initial = const FilesNativeState(
      path: '/t/music',
      selectedPath: '/t/music/song.ogg',
    );
    await pumpApp(tester, width: 800);

    await tester.tap(find.byTooltip('Up'));
    await tester.pumpAndSettle();

    expect(state().path, '/t');
    expect(state().selectedPath, isNull);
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

  group('trash', () {
    setUp(
      () => _initial = const FilesNativeState(
        path: _trash,
        selectedPath: '$_trash/old.txt',
      ),
    );

    testWidgets('Delete there deletes for good, once confirmed', (
      tester,
    ) async {
      await pumpApp(tester, width: 800);
      await focus(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(
        find.text('Delete 1 item forever? This cannot be undone.'),
        findsOneWidget,
      );
      expect(operations.requests, isEmpty);

      await tester.tap(find.widgetWithText(FilledButton, 'Delete forever'));
      await tester.pumpAndSettle();
      expect((operations.requests.single as FileDeleteForeverRequest).paths, [
        '$_trash/old.txt',
      ]);
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('a cancelled deletion deletes nothing', (tester) async {
      await pumpApp(tester, width: 800);

      await tester.tap(find.text('Empty trash'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(operations.requests, isEmpty);
      expect(find.textContaining('forever?'), findsNothing);
    });

    testWidgets('the menu restores an entry', (tester) async {
      await pumpApp(tester, width: 800);

      await tester.tap(find.text('older.txt'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('Cut'), findsNothing);
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();

      expect((operations.requests.single as FileRestoreRequest).paths, [
        '$_trash/older.txt',
      ]);
      await tester.pump(filesTaskDoneDuration);
    });

    testWidgets('a trashed folder is only looked at and copied out', (
      tester,
    ) async {
      _initial = const FilesNativeState(
        path: '$_trash/dir',
        selectedPath: '$_trash/dir/inner.txt',
      );
      await pumpApp(tester, width: 800);
      await focus(tester);
      _FakeClipboard.content = (paths: ['/t/notes.txt'], cut: false);

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
      await chord(
        tester,
        LogicalKeyboardKey.control,
        LogicalKeyboardKey.keyN,
        second: LogicalKeyboardKey.shift,
      );
      await tester.pumpAndSettle();
      expect(operations.requests, isEmpty);

      await tester.tap(find.text('inner.txt').first, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Rename'), findsNothing);
      expect(find.text('Move to trash'), findsNothing);
      expect(find.text('Restore'), findsNothing);
    });

    test('nothing is dropped into a trash or its folders', () {
      const data = FilesDragData(paths: ['/t/notes.txt'], directory: '/t');
      expect(filesCanDrop(data, _trash), isFalse);
      expect(filesCanDrop(data, '$_trash/dir'), isFalse);
      expect(filesCanDrop(data, '/t/docs'), isTrue);
      expect(isInTrashFiles('$_trash/dir/deeper'), isTrue);
      expect(isInTrashFiles('/home/me/.local/share/Trash'), isFalse);
    });
  });

  group('filesTaskProgress', () {
    FilesTaskRunning running(FileProgress? progress) => FilesTaskRunning(
      id: 0,
      request: const FileTrashRequest(paths: ['/a']),
      job: _DoneJob(Future.value(const FileOperationResult(changes: []))),
      progress: progress,
    );

    test('is the share done of the long operations', () {
      expect(filesTaskProgress(const FilesTasksState()), isNull);
      expect(filesTaskProgress(FilesTasksState(tasks: [running(null)])), (
        value: null,
      ));
      expect(
        filesTaskProgress(
          FilesTasksState(
            tasks: [
              running(
                const FileProgress(
                  doneBytes: 25,
                  totalBytes: 100,
                  doneItems: 0,
                  totalItems: 1,
                ),
              ),
            ],
          ),
        ),
        (value: 0.25),
      );
    });
  });

  group('FilesNavigation', () {
    const start = FilesNativeState(path: '/a/b');

    test('going up selects nothing: the parent shows its own preview', () {
      final up = start.up();
      expect(up.path, '/a');
      expect(up.selectedPath, isNull);
      // An ancestor reached any other way (the breadcrumb) too.
      expect(start.goTo('/').selectedPath, isNull);
    });

    test('the roots go up to the Places level, which has no parent', () {
      const roots = {'/home/user', '/home/user/.local/share/Trash/files'};
      expect(
        const FilesNativeState(path: '/').up(roots: roots),
        const FilesNativeState(path: filesPlacesPath),
      );
      expect(
        const FilesNativeState(path: '/home/user').up(roots: roots),
        const FilesNativeState(path: filesPlacesPath),
      );
      // Below a root, up is the folder's parent.
      expect(
        const FilesNativeState(path: '/home/user/Music').up(roots: roots).path,
        '/home/user',
      );
      expect(const FilesNativeState(path: '/home').up(roots: roots).path, '/');
      const places = FilesNativeState(path: filesPlacesPath);
      expect(places.up(roots: roots), places);
      expect(
        filesParentOf('$filesVolumePrefix/dev/sdb1', roots: roots),
        filesPlacesPath,
      );
    });

    test('the Places level slides as the level above every root', () {
      expect(
        filesNavigationDirection(filesPlacesPath, '/'),
        FilesNavigationDirection.forward,
      );
      expect(
        filesNavigationDirection('/home/user', filesPlacesPath),
        FilesNavigationDirection.backward,
      );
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

    test('two roots are siblings, whatever their depth', () {
      expect(
        filesNavigationDirection(
          '/home/user',
          '/home/user/.local/share/Trash/files',
          roots: {'/', '/home/user', '/home/user/.local/share/Trash/files'},
        ),
        FilesNavigationDirection.none,
      );
    });
  });
}
