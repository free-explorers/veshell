import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/files_app/model/files_layout.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/files_app/provider/files_controller.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// A Files tile, without its persistence: it only keeps its state.
class _Tile extends ApplicationTileState {
  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: 'veshell.files'),
    source: const TileSource.native(
      state: FilesNativeState(path: '/folder'),
      isOpen: true,
    ),
  );

  @override
  void updateNativeState(NativeState nativeState) => state = state.copyWith(
    source: state.native!.copyWith(state: nativeState),
  );
}

FileEntry _file(String name, {String folder = '/folder'}) => FileEntry(
  name: name,
  path: DirectoryPath('$folder/$name'),
  isDirectory: false,
  size: 0,
);

void main() {
  const windowId = ApplicationTileId('files');
  late ProviderContainer container;
  late FilesController files;
  final entries = [_file('a'), _file('b'), _file('c')];

  FilesNativeState tile() =>
      container.read(applicationTileStateProvider(windowId)).native!.state
          as FilesNativeState;

  void show(String path, List<FileEntry> listed) => files.sync(
    state: tile().copyWith(path: path),
    entries: listed,
    roots: const {},
    untitledFolder: 'Untitled',
  );

  setUp(() {
    container = ProviderContainer(
      overrides: [applicationTileStateProvider.overrideWith2((_) => _Tile())],
    )..listen(applicationTileStateProvider(windowId), (_, _) {});
    files = FilesController(
      container: container,
      windowId: windowId,
      focusNode: FocusNode(),
    );
    show('/folder', entries);
  });

  tearDown(() {
    files.dispose();
    container.dispose();
  });

  test('a long press starts picking, and the last pick ends it', () {
    files.enterSelectionMode(entries[0]);
    expect(files.selectionMode, isTrue);
    expect(files.marked, {'/folder/a'});
    expect(tile().selectedPath, '/folder/a');

    files.tapCurrent(entries[1], FilesLayout.wide);
    expect(files.marked, {'/folder/a', '/folder/b'});
    expect(files.selection(), ['/folder/a', '/folder/b']);

    files
      ..tapCurrent(entries[0], FilesLayout.wide)
      ..tapCurrent(entries[1], FilesLayout.wide);
    expect(files.marked, isEmpty);
    expect(files.selectionMode, isFalse);
  });

  test('a drag carries the picks it starts on, else its own entry', () {
    files
      ..enterSelectionMode(entries[0])
      ..tapCurrent(entries[2], FilesLayout.wide)
      ..leaveSelectionMode()
      ..selectAll();

    expect(files.dragDataFor(entries[1], '/folder').paths, [
      '/folder/a',
      '/folder/b',
      '/folder/c',
    ]);
    // An entry of the parent column carries only itself.
    final parentEntry = _file('folder', folder: '');
    expect(files.dragDataFor(parentEntry, '/').paths, ['/folder']);
  });

  test('another folder forgets what was picked in this one', () {
    files
      ..enterSelectionMode(entries[0])
      ..renameInList('/folder/b')
      ..previewOpen = true;

    show('/other', const []);

    expect(files.marked, isEmpty);
    expect(files.selectionMode, isFalse);
    expect(files.renaming, isNull);
    expect(files.previewOpen, isFalse);
  });

  test('a file pressed on a narrow tile opens its preview', () {
    files.tapCurrent(entries[1], FilesLayout.narrow);

    expect(tile().selectedPath, '/folder/b');
    expect(files.previewOpen, isTrue);
  });
}
