import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/directory_listing.dart';
import 'package:shell/file_explorer/provider/file_opener.dart';
import 'package:shell/file_explorer/provider/files_places.dart';
import 'package:shell/file_explorer/widget/files_drag.dart';
import 'package:shell/file_preview/widget/media_preview.dart';
import 'package:shell/files_app/model/files_layout.dart';
import 'package:shell/files_app/model/files_navigation.dart';
import 'package:shell/files_app/model/files_shortcut.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/files_app/provider/files_clipboard.dart';
import 'package:shell/files_app/provider/files_tasks.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/udisks.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volumes.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/shared/util/selection.dart';
import 'package:shell/shortcut_manager/model/super_key.dart';
import 'package:shell/window/model/dialog_area_entry.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/selected_dialog_for_window.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

/// What a Files tile does, apart from how it shows it: what is picked, what
/// is renamed, the operations on the entries, and the keys.
///
/// The folder, the cursor and the scroll position are the tile's state
/// ([FilesNativeState]), written back through the tile; what lasts only
/// while the folder is shown (the marks, the name edited, the selection
/// mode) lives here, and is forgotten when another folder is shown.
///
/// [sync] gives it, on each build, what that build shows.
class FilesController extends ChangeNotifier {
  FilesController({
    required this.container,
    required this.windowId,
    required this.focusNode,
  });

  /// The shell's providers, which it reads and refreshes.
  final ProviderContainer container;
  final ApplicationTileId windowId;

  /// The tile's focus node: given back the keyboard when a name edit ends.
  final FocusNode focusNode;

  /// The play/pause key of the video or song previewed.
  final playbackKeys = MediaPlaybackKeys();

  var _disposed = false;

  /// Whether the tile still shows Files: an operation that ends later acts
  /// on it only then.
  bool get mounted => !_disposed;

  // ---------------------------------------------------------------------------
  // What the build shows
  // ---------------------------------------------------------------------------

  late FilesNativeState _state;
  List<FileEntry>? _entries;
  Set<String> _roots = const {};
  String _untitledFolder = '';

  /// The folder shown, its entries once listed, the folders whose parent is
  /// the Places level, and the name a new folder gets. Another folder than
  /// the last one forgets what was picked in it.
  void sync({
    required FilesNativeState state,
    required List<FileEntry>? entries,
    required Set<String> roots,
    required String untitledFolder,
  }) {
    final moved = _synced && state.path != _state.path;
    _synced = true;
    _state = state;
    _entries = entries;
    _roots = roots;
    _untitledFolder = untitledFolder;
    if (moved) {
      // Within the build that shows the new folder: nothing to notify.
      _marked = const {};
      _anchor = null;
      _renaming = null;
      _renamingInHeader = false;
      _selectionMode = false;
      _previewOpen = false;
    }
  }

  var _synced = false;

  FilesNativeState get state => _state;
  List<FileEntry>? get entries => _entries;
  Set<String> get roots => _roots;

  /// The entry under the cursor, once listed.
  FileEntry? get selected {
    final path = _state.selectedPath;
    if (path == null) {
      return null;
    }
    return _entries?.firstWhereOrNull((entry) => entry.path.path == path);
  }

  /// In a trash, entries restore or go for good instead.
  bool get inTrash => isTrashFilesFolder(_state.path);

  /// Inside a trash, a trashed folder too: nothing is made, moved or
  /// renamed there.
  bool get trashed => isInTrashFiles(_state.path);

  /// The Places level: roots to go to, nothing to copy, rename or drop on.
  bool get inPlaces => isFilesPseudoPath(_state.path);

  // ---------------------------------------------------------------------------
  // What lasts while the folder is shown
  // ---------------------------------------------------------------------------

  Set<String> _marked = const {};
  String? _anchor;
  Set<String> _leaving = const {};
  String? _renaming;
  var _renamingInHeader = false;
  var _selectionMode = false;
  var _previewOpen = false;

  /// A folder entered from the keyboard: its first entry is selected once
  /// it is listed, so the keyboard goes on from there.
  String? selectFirstIn;

  /// A press while a name is edited: it ends the edit (by taking the
  /// keyboard from the field), and its click selects or opens nothing.
  bool pressEndedRename = false;

  /// More entries picked with Ctrl or Shift, besides the selected one (the
  /// cursor the keyboard moves): they are what the operations act on.
  Set<String> get marked => _marked;

  /// Entries an operation takes out of their folder (trashed, restored,
  /// deleted): dimmed while it runs, until their folder is listed again
  /// without them, rather than looking untouched then vanishing.
  Set<String> get leaving => _leaving;

  /// The entry whose name is being edited in place.
  String? get renaming => _renaming;

  /// Whether it is edited in the preview's header (from its pencil) rather
  /// than in the list.
  bool get renamingInHeader => _renamingInHeader;

  /// The name edited in the list, if it is there.
  String? get renamingInList => _renamingInHeader ? null : _renaming;

  /// Entered by a long press (touch): the rows show check boxes, a tap
  /// toggles an entry, and the toolbar gives way to the selection's
  /// actions. It ends with its last pick.
  bool get selectionMode => _selectionMode;

  /// The narrow layout's full-tile preview, closed again by any navigation.
  bool get previewOpen => _previewOpen;

  set previewOpen(bool open) {
    if (_previewOpen != open) {
      _previewOpen = open;
      notifyListeners();
    }
  }

  void _mark(Set<String> marked, {String? anchor}) {
    _marked = marked;
    _anchor = anchor;
    if (marked.isEmpty) {
      _selectionMode = false;
    }
    notifyListeners();
  }

  void _rename(String? path, {bool inHeader = false}) {
    _renaming = path;
    _renamingInHeader = path != null && inHeader;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // The tile's state
  // ---------------------------------------------------------------------------

  /// The tile's state as it is now, not as the last build saw it: two keys
  /// in one frame (a key repeat) both count.
  FilesNativeState? get _current {
    final current = container
        .read(applicationTileStateProvider(windowId))
        .native
        ?.state;
    return current is FilesNativeState ? current : null;
  }

  /// Applies [change] to the tile's state as it is now.
  void update(FilesNativeState Function(FilesNativeState) change) {
    final current = _current;
    if (current == null) {
      return;
    }
    container
        .read(applicationTileStateProvider(windowId).notifier)
        .updateNativeState(change(current));
  }

  /// The folder shown, as it is now.
  String get _shownPath => _current?.path ?? _state.path;

  /// Whether [path] is the folder shown or holds it.
  bool _holdsShown(String path) {
    final shown = _shownPath;
    return p.equals(path, shown) || p.isWithin(path, shown);
  }

  // ---------------------------------------------------------------------------
  // The folder shown
  // ---------------------------------------------------------------------------

  /// Selects the first entry of the folder entered from the keyboard, once
  /// it is listed.
  void selectFirstWhenListed() {
    final pending = selectFirstIn;
    if (pending == null) {
      return;
    }
    if (pending != _state.path) {
      selectFirstIn = null;
      return;
    }
    final entries = _entries;
    if (entries == null) {
      return;
    }
    selectFirstIn = null;
    if (entries.isNotEmpty && selected == null) {
      final first = entries.first.path.path;
      final path = _state.path;
      // After the build: it writes the tile's state.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          update((s) => s.path == path ? s.select(first) : s);
        }
      });
    }
  }

  /// Gets the folder [path] ready to show: the places read again (a volume
  /// plugged in, a bookmark added), an unmounted volume mounted then shown,
  /// a trash given its `files/` before its first entry.
  void prepare(String path) {
    if (path == filesPlacesPath) {
      // After the build: effects run during it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          container.invalidate(filesPlacesProvider);
        }
      });
    } else if (path.startsWith(filesVolumePrefix)) {
      unawaited(_mount(path));
    } else if (isTrashFilesFolder(path) && !Directory(path).existsSync()) {
      try {
        Directory(path).createSync(recursive: true);
      } on FileSystemException {
        // Shown as the folder's error.
      }
      // After the build: effects run during it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          container.invalidate(directoryListingProvider(DirectoryPath(path)));
        }
      });
    }
  }

  Future<void> _mount(String path) async {
    final device = path.substring(filesVolumePrefix.length);
    String? mountPoint;
    try {
      mountPoint = await filesMountVolume(
        container.read(volumesProvider),
        container.read(udisksServiceProvider),
        device,
      );
    } on Object catch (error) {
      platformLog.warning('Could not mount $device: $error');
    }
    if (!mounted) {
      return;
    }
    container.invalidate(filesPlacesProvider);
    update(
      (s) => s.path != path
          ? s
          : mountPoint == null
          ? s.goTo(filesPlacesPath, select: path)
          : s.goTo(mountPoint),
    );
  }

  // ---------------------------------------------------------------------------
  // Picking
  // ---------------------------------------------------------------------------

  /// The entries the operations act on, in the list's order.
  List<String> selection() {
    final list = _entries ?? const <FileEntry>[];
    if (_marked.isNotEmpty) {
      return [
        for (final entry in list)
          if (_marked.contains(entry.path.path)) entry.path.path,
      ];
    }
    final cursor = _current?.selectedPath;
    return [
      for (final entry in list)
        if (entry.path.path == cursor) entry.path.path,
    ];
  }

  void unmark(String? anchor) => _mark(const {}, anchor: anchor);

  /// Marks the entries from [from] to [path].
  void _markRange(String from, String path) {
    final list = _entries ?? const <FileEntry>[];
    final end = list.indexWhere((entry) => entry.path.path == path);
    var start = list.indexWhere((entry) => entry.path.path == from);
    if (end < 0) {
      return;
    }
    if (start < 0) {
      start = end;
    }
    final (low, high) = start <= end ? (start, end) : (end, start);
    _mark({
      for (final entry in list.sublist(low, high + 1)) entry.path.path,
    }, anchor: from);
  }

  /// Selects what an operation left in this folder: the first as the
  /// cursor, all of them marked.
  void _selectLanded(List<String> paths) {
    if (!mounted) {
      return;
    }
    final current = _current;
    if (current == null) {
      return;
    }
    final here = [
      for (final path in paths)
        if (p.equals(p.dirname(path), current.path)) path,
    ];
    if (here.isEmpty) {
      return;
    }
    update((s) => s.select(here.first));
    _mark(here.length > 1 ? here.toSet() : const {}, anchor: here.first);
  }

  void selectAll() {
    final list = _entries;
    if (list != null && list.isNotEmpty) {
      _mark({for (final entry in list) entry.path.path}, anchor: _anchor);
    }
  }

  /// A click with Ctrl adds or removes [entry]; with Shift, it marks the
  /// range from the anchor. Returns whether a modifier took the click.
  bool _pickWithModifiers(FileEntry entry) {
    final keyboard = HardwareKeyboard.instance;
    final path = entry.path.path;
    if (keyboard.isControlPressed) {
      _toggleMark(path, withSelected: true);
      return true;
    }
    if (keyboard.isShiftPressed) {
      _markRange(_anchor ?? _state.selectedPath ?? path, path);
      update((s) => s.select(path));
      return true;
    }
    return false;
  }

  /// Marks [path], or no longer, and selects it. With [withSelected], the
  /// entry selected joins the marks when there are none yet.
  void _toggleMark(String path, {bool withSelected = false}) {
    final selectedPath = _state.selectedPath;
    final next = {
      ..._marked,
      if (withSelected && _marked.isEmpty && selectedPath != null) selectedPath,
    };
    if (!next.remove(path)) {
      next.add(path);
    }
    _mark(next, anchor: path);
    update((s) => s.select(path));
  }

  /// A long press picked [entry] up: the selection mode starts with it.
  void enterSelectionMode(FileEntry entry) {
    final path = entry.path.path;
    if (!_selectionMode) {
      _selectionMode = true;
      _mark({path}, anchor: path);
    } else {
      _mark({..._marked, path}, anchor: path);
    }
    update((s) => s.select(path));
  }

  void leaveSelectionMode() {
    _selectionMode = false;
    unmark(_state.selectedPath);
  }

  void _moveSelection(int delta, {bool extend = false}) {
    final entries = _entries;
    if (entries == null || entries.isEmpty) {
      return;
    }
    String? origin;
    String? moved;
    update((current) {
      origin = current.selectedPath;
      final index = entries.indexWhere(
        (entry) => entry.path.path == current.selectedPath,
      );
      final next = nextSelectionIndex(
        currentIndex: index,
        delta: delta,
        length: entries.length,
      );
      moved = entries[next].path.path;
      return current.select(moved);
    });
    final to = moved;
    if (to == null) {
      return;
    }
    if (extend) {
      _markRange(_anchor ?? origin ?? to, to);
    } else {
      unmark(to);
    }
  }

  // ---------------------------------------------------------------------------
  // Opening
  // ---------------------------------------------------------------------------

  void openEntry(FileEntry entry) {
    if (entry.isDirectory) {
      update((s) => s.goTo(entry.path.path));
    } else {
      unawaited(
        container.read(fileOpenerProvider.notifier).openFile(entry.path),
      );
    }
  }

  /// Opens [entry] from the keyboard: a folder is entered with its first
  /// entry selected once listed, for the keyboard to go on.
  void _enterFromKeyboard(FileEntry entry) {
    if (entry.isDirectory) {
      selectFirstIn = entry.path.path;
    }
    openEntry(entry);
  }

  /// A press on [entry] of the folder shown, in [layout].
  void tapCurrent(FileEntry entry, FilesLayout layout) {
    if (pressEndedRename) {
      pressEndedRename = false;
      return;
    }
    if (_selectionMode) {
      _toggleMark(entry.path.path);
      return;
    }
    if (_pickWithModifiers(entry)) {
      return;
    }
    final hadMarks = _marked.isNotEmpty;
    unmark(entry.path.path);
    if (entry.isDirectory) {
      update((s) => s.goTo(entry.path.path));
      return;
    }
    if (layout == FilesLayout.narrow) {
      update((s) => s.select(entry.path.path));
      previewOpen = true;
      return;
    }
    // A file is selected first; activating it again opens it.
    if (_state.selectedPath == entry.path.path && !hadMarks) {
      openEntry(entry);
    } else {
      update((s) => s.select(entry.path.path));
    }
  }

  /// A press on [entry] of the parent column.
  void tapParent(FileEntry entry) {
    if (pressEndedRename) {
      pressEndedRename = false;
      return;
    }
    // A sibling folder shows at once, at the same depth; a file makes the
    // parent the current folder with the file selected.
    if (entry.isDirectory) {
      update((s) => s.goTo(entry.path.path));
    } else if (filesParentOf(_state.path, roots: _roots) case final parent?) {
      update((s) => s.goTo(parent, select: entry.path.path));
    }
  }

  /// The application that opens a terminal in a folder, when there is one.
  NativeApplication? get terminal =>
      nativeApplicationOpeningDirectories('TerminalEmulator');

  /// A terminal in [path], in a tile next to this one.
  void openTerminalHere(String path) {
    final workspaceId = container
        .read(windowWorkspaceMapProvider)
        .get(windowId);
    final state = terminal?.stateForDirectory(path);
    if (state == null) {
      return;
    }
    if (workspaceId == null) {
      // Shown over another tile: in the next tab.
      final hostedTiles = container.read(hostedTilesProvider.notifier);
      if (hostedTiles.hostOf(windowId) case final host?) {
        final tile = hostedTiles.open(state, host: host);
        container
            .read(selectedDialogForWindowProvider(host).notifier)
            .select(HostedTileEntry(tile));
      }
      return;
    }
    final tile = container
        .read(windowManagerProvider.notifier)
        .createNativeWindow(
          state,
          private: container
              .read(applicationTileStateProvider(windowId))
              .private,
        );
    unawaited(
      container
          .read(workspaceStateProvider(workspaceId).notifier)
          .insertWindowAfterSelected(tile),
    );
  }

  // ---------------------------------------------------------------------------
  // Operations
  // ---------------------------------------------------------------------------

  FilesTasks get _tasks =>
      container.read(filesTasksProvider(windowId).notifier);

  Future<FileOperationResult?> _run(
    FileOperationRequest request, {
    bool thenRename = false,
  }) async {
    final result = await _tasks.start(request);
    if (result == null || !mounted) {
      return result;
    }
    _selectLanded(result.landedPaths);
    if (thenRename && result.error == null) {
      _rename(result.landedPaths.firstOrNull);
    }
    return result;
  }

  /// Runs [request], which takes [paths] out of their folders, those
  /// entries dimmed until it is done and their folders listed again.
  Future<FileOperationResult?> _runLeaving(
    List<String> paths,
    FileOperationRequest request,
  ) async {
    _leaving = {..._leaving, ...paths};
    notifyListeners();
    try {
      final result = await _run(request);
      if (result != null && mounted) {
        // The rows go with the new listing, never back for a frame.
        for (final folder in {for (final path in paths) p.dirname(path)}) {
          try {
            await container.read(
              directoryListingProvider(DirectoryPath(folder)).future,
            );
          } on Object {
            // Shown as the folder's error.
          }
        }
      }
      return result;
    } finally {
      if (mounted) {
        _leaving = {..._leaving}..removeAll(paths);
        notifyListeners();
      }
    }
  }

  /// Puts [paths] (the selection by default) on the clipboard.
  void copy({required bool cut, List<String>? paths}) {
    paths ??= selection();
    if (paths.isNotEmpty) {
      unawaited(
        container.read(filesClipboardProvider.notifier).write(paths, cut: cut),
      );
      // Nothing moves before a paste: the bar says the entries are ready.
      _tasks.noteClipboard(paths.length, cut: cut);
    }
  }

  /// Pastes the clipboard into [into], the folder shown by default.
  Future<void> paste({String? into}) async {
    final destination = into ?? _state.path;
    if (isInTrashFiles(destination)) {
      return;
    }
    final clipboard = container.read(filesClipboardProvider.notifier);
    final files = await clipboard.read();
    if (files == null || !mounted) {
      return;
    }
    final result = await _run(
      FileTransferRequest(
        kind: files.cut ? FileTransferKind.move : FileTransferKind.copy,
        sources: files.paths,
        destination: destination,
      ),
    );
    // A cut is pasted once: the clipboard then holds the files where they
    // landed, to be copied, unless something else was copied meanwhile.
    if (!files.cut ||
        result == null ||
        result.error != null ||
        result.cancelled) {
      return;
    }
    final now = await clipboard.read();
    if (now != null && now.cut && listEquals(now.paths, files.paths)) {
      await clipboard.write(result.landedPaths, cut: false);
    }
  }

  /// Runs [request] on [paths], which leave the folder: nothing is
  /// selected after them, so the preview shows no other entry unasked.
  void removeFromFolder(List<String> paths, FileOperationRequest request) {
    if (paths.isEmpty) {
      return;
    }
    if (paths.contains(_state.selectedPath)) {
      update((s) => s.select(null));
    }
    unmark(null);
    unawaited(_runLeaving(paths, request));
  }

  /// Runs [request], which removes [path] from [folder], for an entry of
  /// the parent column: when it is the folder shown, the tile goes to
  /// [folder] once it is gone.
  Future<void> removeFromParent(
    String path,
    String folder,
    FileOperationRequest request,
  ) async {
    final result = await _runLeaving([path], request);
    if (result != null &&
        result.error == null &&
        !result.cancelled &&
        mounted &&
        _holdsShown(path)) {
      update((s) => s.goTo(folder));
    }
  }

  void trash() {
    // A trashed folder's entries go with it: only the trash's own restore
    // or delete for good.
    if (trashed && !inTrash) {
      return;
    }
    final paths = selection();
    removeFromFolder(paths, removeRequest(paths));
  }

  /// What removes [paths] from [folder] (the one shown by default): deleting
  /// them for good in the trash, else trashing them.
  FileOperationRequest removeRequest(List<String> paths, {String? folder}) =>
      (folder == null ? inTrash : isTrashFilesFolder(folder))
      ? FileDeleteForeverRequest(paths: paths)
      : FileTrashRequest(paths: paths);

  void restore() {
    final paths = selection();
    removeFromFolder(paths, FileRestoreRequest(paths: paths));
  }

  void emptyTrash() {
    final paths = [
      for (final entry in _entries ?? const <FileEntry>[]) entry.path.path,
    ];
    if (paths.isNotEmpty) {
      unawaited(_run(FileDeleteForeverRequest(paths: paths)));
    }
  }

  void newFolder() {
    if (trashed) {
      return;
    }
    unawaited(
      _run(
        FileCreateFolderRequest(directory: _state.path, name: _untitledFolder),
        thenRename: true,
      ),
    );
  }

  Future<void> undo() async {
    final result = await _tasks.undo();
    if (result != null && mounted) {
      _selectLanded(result.landedPaths);
    }
  }

  // ---------------------------------------------------------------------------
  // Renaming
  // ---------------------------------------------------------------------------

  /// Edits the name of the one entry selected, in the list.
  void startRename() {
    final paths = selection();
    if (paths.length == 1) {
      unmark(paths.single);
      _rename(paths.single);
    }
  }

  /// Edits the name of [path], in the list, wherever it is listed.
  void renameInList(String path) => _rename(path);

  /// Edits [entry]'s name in the preview's header; null when it cannot be
  /// renamed there.
  VoidCallback? renameInHeader(FileEntry entry) {
    if (inPlaces || trashed) {
      return null;
    }
    return () {
      unmark(entry.path.path);
      _rename(entry.path.path, inHeader: true);
    };
  }

  /// Ends the edit of [path]'s name, with [name] when it was confirmed.
  void finishRename(String path, String? name) {
    _rename(null);
    focusNode.requestFocus();
    if (name != null) {
      unawaited(_renameEntry(path, name));
    }
  }

  Future<void> _renameEntry(String path, String name) async {
    final result = await _run(FileRenameRequest(path: path, name: name));
    final landed = result?.landedPaths.firstOrNull;
    // Renaming the folder shown (from the parent column) or one holding
    // it follows it to its new name.
    if (landed != null && result!.error == null && _holdsShown(path)) {
      final shown = _shownPath;
      update((s) => s.goTo(p.join(landed, p.relative(shown, from: path))));
    }
  }

  // ---------------------------------------------------------------------------
  // Dragging
  // ---------------------------------------------------------------------------

  /// What dragging [entry] carries: the picks it belongs to, else itself.
  FilesDragData dragDataFor(FileEntry entry, String directory) {
    final path = entry.path.path;
    final list = p.equals(directory, _state.path)
        ? _entries ?? const <FileEntry>[]
        : const <FileEntry>[];
    final picked =
        list.isNotEmpty && (_marked.contains(path) || _selectionMode);
    return FilesDragData(
      paths: picked
          ? [
              for (final other in list)
                if (_marked.contains(other.path.path) ||
                    other.path.path == path)
                  other.path.path,
            ]
          : [path],
      directory: directory,
    );
  }

  /// Moves or copies dropped entries into [folder].
  void dropInto(FilesDragData data, String folder) {
    if (isInTrashFiles(folder)) {
      return;
    }
    final sources = [
      for (final path in data.paths)
        if (!p.equals(p.dirname(path), folder)) path,
    ];
    if (sources.isEmpty) {
      return;
    }
    if (_selectionMode) {
      leaveSelectionMode();
    }
    unawaited(
      _run(
        FileTransferRequest(
          kind: filesDropKind(sources, folder),
          sources: sources,
          destination: folder,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Keys
  // ---------------------------------------------------------------------------

  KeyEventResult onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // The name being edited takes every key.
    if (_renaming != null) {
      return KeyEventResult.ignored;
    }
    // A Super chord is the shell's, even one it binds to nothing: no plain
    // key of the list.
    if (isSuperKeyPressed()) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final shift = keyboard.isShiftPressed;
    final shortcut = FilesShortcut.of(event);
    // The Places level only moves: no entry there is copied, renamed or
    // trashed, and nothing is made in it.
    if (inPlaces &&
        (shortcut != null
            ? shortcut != FilesShortcut.undo
            : keyboard.isControlPressed)) {
      return KeyEventResult.ignored;
    }
    final selected = this.selected;
    // An operation runs once per press, never on a key repeat.
    final press = event is KeyDownEvent;
    switch (shortcut) {
      case null:
        break;
      case FilesShortcut.newFolder:
        if (press) newFolder();
      case FilesShortcut.selectAll:
        selectAll();
      case FilesShortcut.copy:
        if (press) copy(cut: false);
      case FilesShortcut.cut:
        if (press && !trashed) copy(cut: true);
      case FilesShortcut.paste:
        if (press && !trashed) unawaited(paste());
      case FilesShortcut.undo:
        if (press) unawaited(undo());
      case FilesShortcut.rename:
        if (press && !trashed) startRename();
      case FilesShortcut.trash:
        if (press) trash();
    }
    if (shortcut != null) {
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1, extend: shift);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1, extend: shift);
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.backspace) {
      // The keyboard keeps its place: on the folder it left.
      update((s) => s.up(roots: _roots, selectLeft: true));
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (selected != null && selected.isDirectory) {
        _enterFromKeyboard(selected);
      }
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (selected != null) {
        _enterFromKeyboard(selected);
      }
    } else if (key == LogicalKeyboardKey.space && playbackKeys.hasPlayer) {
      // The video or song previewed plays or pauses, as in a player.
      if (press) playbackKeys.togglePlayback();
    } else if (key == LogicalKeyboardKey.escape && _marked.isNotEmpty) {
      leaveSelectionMode();
    } else if (key == LogicalKeyboardKey.escape && _previewOpen) {
      previewOpen = false;
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
