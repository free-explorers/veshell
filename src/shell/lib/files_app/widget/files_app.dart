import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/application/util/normalizing_svg_file_loader.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/provider/directory_listing.dart';
import 'package:shell/file_explorer/provider/file_explorer_settings.dart';
import 'package:shell/file_explorer/provider/file_opener.dart';
import 'package:shell/file_explorer/provider/filtered_entry_list.dart';
import 'package:shell/file_explorer/widget/file_explorer_view.dart';
import 'package:shell/file_preview/provider/file_preview.dart';
import 'package:shell/file_preview/widget/file_preview_view.dart';
import 'package:shell/file_preview/widget/media_preview.dart';
import 'package:shell/files_app/model/file_operations.dart';
import 'package:shell/files_app/model/files_layout.dart';
import 'package:shell/files_app/model/files_navigation.dart';
import 'package:shell/files_app/model/files_places.dart';
import 'package:shell/files_app/provider/files_clipboard.dart';
import 'package:shell/files_app/provider/files_places.dart';
import 'package:shell/files_app/provider/files_tasks.dart';
import 'package:shell/files_app/widget/files_drag.dart';
import 'package:shell/files_app/widget/files_entry_icon.dart';
import 'package:shell/files_app/widget/files_rename_field.dart';
import 'package:shell/files_app/widget/files_split.dart';
import 'package:shell/files_app/widget/files_task_bar.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_state.serializable.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/udisks.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volumes.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/persistent_window_state.dart';
import 'package:vector_graphics/vector_graphics_compat.dart'
    show RenderingStrategy;

/// How long the panes take to slide to the next folder.
const filesSlideDuration = Duration(milliseconds: 220);

/// How many entries the folder mosaic shows before "+N".
const filesMosaicLimit = 60;

/// The Files application in an open tile.
///
/// Everything it shows comes from the tile's [state] (folder, selection,
/// scroll position) and every move writes it back through the tile,
/// so the layout can change with the tile's width, and the tile can close and
/// reopen, without losing the position.
class FilesApp extends HookConsumerWidget {
  const FilesApp({
    required this.windowId,
    required this.state,
    required this.focusNode,
    super.key,
  });

  final PersistentWindowId windowId;
  final FilesNativeState state;

  /// The tile's primary focus node: the keyboard always acts on the current
  /// folder's list.
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Each change applies to the tile's state as it is now, not to the one
    // this build saw: two keys in one frame (a key repeat) both count.
    void update(FilesNativeState Function(FilesNativeState) change) {
      final current = ref
          .read(persistentWindowStateProvider(windowId))
          .nativeState;
      if (current is! FilesNativeState) {
        return;
      }
      ref
          .read(persistentWindowStateProvider(windowId).notifier)
          .updateNativeState(change(current));
    }

    final current = DirectoryPath(state.path);
    final entries = sortedEntriesOf(ref, current);
    final entryList = entries.value;
    final selected = entryList == null
        ? null
        : _entryAt(entryList, state.selectedPath);

    // A folder entered from the keyboard selects its first entry once
    // listed, so the keyboard goes on from there; one clicked selects
    // nothing (the click's target is the folder).
    final selectFirstIn = useRef<String?>(null);
    useEffect(() {
      final pending = selectFirstIn.value;
      if (pending == null) {
        return null;
      }
      if (pending != state.path) {
        selectFirstIn.value = null;
        return null;
      }
      if (entryList == null) {
        return null;
      }
      selectFirstIn.value = null;
      if (entryList.isNotEmpty && selected == null) {
        final first = entryList.first.path.path;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            update((s) => s.path == state.path ? s.select(first) : s);
          }
        });
      }
      return null;
    }, [entryList, state.path]);

    // Touch gets larger targets; a mouse or a touchpad keeps the list dense.
    final isTouch = useState(false);

    // The folders whose parent is the Places level.
    final rootPlaces = ref.watch(filesRootsProvider);
    final roots = {for (final root in rootPlaces) root.path};

    // Which way the panes slide: from the depth of the folder we come from,
    // decided once per move. The builds that follow the move (the entered
    // folder's listing arriving, its first entry being selected) must keep
    // it: they rebuild the running slide, which would otherwise stop dead.
    final slide = useRef((
      path: state.path,
      direction: FilesNavigationDirection.none,
    ));
    if (slide.value.path != state.path) {
      slide.value = (
        path: state.path,
        direction: filesNavigationDirection(
          slide.value.path,
          state.path,
          roots: roots,
        ),
      );
    }
    final direction = slide.value.direction;

    // The narrow layout's full-tile preview, closed again by any navigation.
    final previewOpen = useState(false);
    final playbackKeys = useMemoized(MediaPlaybackKeys.new);
    useEffect(() {
      previewOpen.value = false;
      return null;
    }, [state.path]);

    final tasks = ref.read(filesTasksProvider(windowId).notifier);
    final canUndo = ref.watch(
      filesTasksProvider(windowId).select((tasks) => tasks.undo != null),
    );

    // More entries picked with Ctrl or Shift, besides the selected one (the
    // cursor the keyboard moves): they are what the operations act on.
    final marked = useState<Set<String>>(const {});
    // Where a Shift range starts.
    final anchor = useRef<String?>(null);
    // Entries an operation takes out of their folder (trashed, restored,
    // deleted): dimmed while it runs, until their folder is listed again
    // without them, rather than looking untouched then vanishing.
    final leaving = useState<Set<String>>(const {});
    // The entry whose name is being edited in place.
    final renaming = useState<String?>(null);
    // Whether it is edited in the preview's header (from its pencil) rather
    // than in the list.
    final renamingInHeader = useState(false);
    // A press while a name is edited: it ends the edit (by taking the
    // keyboard from the field), and its click selects or opens nothing.
    final pressEndedRename = useRef(false);
    // Entered by a long press (touch): the rows show check boxes, a tap
    // toggles an entry, and the toolbar gives way to the selection's actions.
    final selectionMode = useState(false);
    useEffect(() {
      marked.value = const {};
      anchor.value = null;
      renaming.value = null;
      renamingInHeader.value = false;
      selectionMode.value = false;
      return null;
    }, [state.path]);
    // The mode ends with its last pick.
    if (selectionMode.value && marked.value.isEmpty) {
      selectionMode.value = false;
    }

    /// The entries the operations act on, in the list's order.
    List<String> selection() {
      final list = entryList ?? const <FileEntry>[];
      if (marked.value.isNotEmpty) {
        return [
          for (final entry in list)
            if (marked.value.contains(entry.path.path)) entry.path.path,
        ];
      }
      final current = ref
          .read(persistentWindowStateProvider(windowId))
          .nativeState;
      final cursor = current is FilesNativeState ? current.selectedPath : null;
      return [
        for (final entry in list)
          if (entry.path.path == cursor) entry.path.path,
      ];
    }

    void unmark(String? newAnchor) {
      marked.value = const {};
      anchor.value = newAnchor;
    }

    /// Marks the entries from the anchor to [path].
    void markRange(String from, String path) {
      final list = entryList ?? const <FileEntry>[];
      final end = list.indexWhere((entry) => entry.path.path == path);
      var start = list.indexWhere((entry) => entry.path.path == from);
      if (end < 0) {
        return;
      }
      if (start < 0) {
        start = end;
      }
      final (low, high) = start <= end ? (start, end) : (end, start);
      anchor.value = from;
      marked.value = {
        for (final entry in list.sublist(low, high + 1)) entry.path.path,
      };
    }

    /// Selects what an operation left in this folder: the first as the
    /// cursor, all of them marked.
    void selectLanded(List<String> paths) {
      if (!context.mounted) {
        return;
      }
      final current = ref
          .read(persistentWindowStateProvider(windowId))
          .nativeState;
      if (current is! FilesNativeState) {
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
      marked.value = here.length > 1 ? here.toSet() : const {};
      anchor.value = here.first;
    }

    Future<FileOperationResult?> run(
      FileOperationRequest request, {
      bool thenRename = false,
    }) async {
      final result = await tasks.start(request);
      if (result == null || !context.mounted) {
        return result;
      }
      selectLanded(result.landedPaths);
      if (thenRename && result.error == null) {
        renaming.value = result.landedPaths.firstOrNull;
        renamingInHeader.value = false;
      }
      return result;
    }

    /// Puts [paths] (the selection by default) on the clipboard.
    void copy({required bool cut, List<String>? paths}) {
      paths ??= selection();
      if (paths.isNotEmpty) {
        unawaited(
          ref.read(filesClipboardProvider.notifier).write(paths, cut: cut),
        );
        // Nothing moves before a paste: the bar says the entries are ready.
        ref
            .read(filesTasksProvider(windowId).notifier)
            .noteClipboard(paths.length, cut: cut);
      }
    }

    /// Pastes the clipboard into [into], the folder shown by default.
    Future<void> paste({String? into}) async {
      final destination = into ?? state.path;
      if (isInTrashFiles(destination)) {
        return;
      }
      final clipboard = ref.read(filesClipboardProvider.notifier);
      final files = await clipboard.read();
      if (files == null || !context.mounted) {
        return;
      }
      final result = await run(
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

    // In a trash, entries restore or go for good instead.
    final inTrash = isTrashFilesFolder(state.path);
    // Inside a trashed folder too: nothing is made, moved or renamed there.
    final trashed = isInTrashFiles(state.path);

    // The Places level: roots to go to, nothing to copy, rename or drop on.
    final inPlaces = isFilesPseudoPath(state.path);

    // Read the places again when they are shown: a volume plugged in, a
    // bookmark added.
    useEffect(() {
      if (state.path == filesPlacesPath) {
        // After the build: effects run during it.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            ref.invalidate(filesPlacesProvider);
          }
        });
      }
      return null;
    }, [state.path == filesPlacesPath]);

    // An unmounted volume entered from the Places level is mounted, then
    // shown; the trash gets its `files/` before its first entry.
    useEffect(() {
      final path = state.path;
      if (path.startsWith(filesVolumePrefix)) {
        final device = path.substring(filesVolumePrefix.length);
        unawaited(() async {
          String? mountPoint;
          try {
            mountPoint = await filesMountVolume(
              ref.read(volumesProvider),
              ref.read(udisksServiceProvider),
              device,
            );
          } on Object catch (error) {
            platformLog.warning('Could not mount $device: $error');
          }
          if (!context.mounted) {
            return;
          }
          ref.invalidate(filesPlacesProvider);
          update(
            (s) => s.path != path
                ? s
                : mountPoint == null
                ? s.goTo(filesPlacesPath, select: path)
                : s.goTo(mountPoint),
          );
        }());
      } else if (isTrashFilesFolder(path) && !Directory(path).existsSync()) {
        try {
          Directory(path).createSync(recursive: true);
        } on FileSystemException {
          // Shown as the folder's error.
        }
        // After the build: effects run during it.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            ref.invalidate(directoryListingProvider(DirectoryPath(path)));
          }
        });
      }
      return null;
    }, [state.path]);

    /// Runs [request], which takes [paths] out of their folders, those
    /// entries dimmed until it is done and their folders listed again.
    Future<FileOperationResult?> runLeaving(
      List<String> paths,
      FileOperationRequest request,
    ) async {
      leaving.value = {...leaving.value, ...paths};
      try {
        final result = await run(request);
        if (result != null && context.mounted) {
          // The rows go with the new listing, never back for a frame.
          for (final folder in {for (final path in paths) p.dirname(path)}) {
            try {
              await ref.read(
                directoryListingProvider(DirectoryPath(folder)).future,
              );
            } on Object {
              // Shown as the folder's error.
            }
          }
        }
        return result;
      } finally {
        if (context.mounted) {
          leaving.value = {...leaving.value}..removeAll(paths);
        }
      }
    }

    /// Runs [request] on [paths], which leave the folder: the selection moves
    /// to the entry after them (before, at the end of the list), as it would
    /// after a removal from any list.
    void removeFromFolder(List<String> paths, FileOperationRequest request) {
      final list = entryList;
      if (paths.isEmpty || list == null) {
        return;
      }
      // The selection moves to the entry after the trashed ones (before, at
      // the end of the list), as it would after a removal from any list.
      final first = list.indexWhere((entry) => paths.contains(entry.path.path));
      FileEntry? neighbor;
      for (final entry in [
        ...list.skip(first),
        ...list.take(first).toList().reversed,
      ]) {
        if (!paths.contains(entry.path.path)) {
          neighbor = entry;
          break;
        }
      }
      if (neighbor != null) {
        final path = neighbor.path.path;
        update((s) => s.select(path));
      }
      unmark(null);
      unawaited(runLeaving(paths, request));
    }

    void trash() {
      // A trashed folder's entries go with it: only the trash's own restore
      // or delete for good.
      if (trashed && !inTrash) {
        return;
      }
      final paths = selection();
      removeFromFolder(
        paths,
        inTrash
            ? FileDeleteForeverRequest(paths: paths)
            : FileTrashRequest(paths: paths),
      );
    }

    void restore() {
      final paths = selection();
      removeFromFolder(paths, FileRestoreRequest(paths: paths));
    }

    void emptyTrash() {
      final paths = [
        for (final entry in entryList ?? const <FileEntry>[]) entry.path.path,
      ];
      if (paths.isNotEmpty) {
        unawaited(run(FileDeleteForeverRequest(paths: paths)));
      }
    }

    void newFolder() => trashed
        ? null
        : unawaited(
            run(
              FileCreateFolderRequest(
                directory: state.path,
                name: context.l10n.untitledFolder,
              ),
              thenRename: true,
            ),
          );

    void startRename() {
      final paths = selection();
      if (paths.length == 1) {
        unmark(paths.single);
        renaming.value = paths.single;
        renamingInHeader.value = false;
      }
    }

    /// The folder shown, as it is now (closures keep the build's).
    String shownPath() {
      final current = ref
          .read(persistentWindowStateProvider(windowId))
          .nativeState;
      return current is FilesNativeState ? current.path : state.path;
    }

    /// Whether [path] is the folder shown or holds it.
    bool holdsShown(String path) {
      final shown = shownPath();
      return p.equals(path, shown) || p.isWithin(path, shown);
    }

    Future<void> renameEntry(String path, String name) async {
      final result = await run(FileRenameRequest(path: path, name: name));
      final landed = result?.landedPaths.firstOrNull;
      // Renaming the folder shown (from the parent column) or one holding
      // it follows it to its new name.
      if (landed != null && result!.error == null && holdsShown(path)) {
        final shown = shownPath();
        update((s) => s.goTo(p.join(landed, p.relative(shown, from: path))));
      }
    }

    void finishRename(String path, String? name) {
      renaming.value = null;
      renamingInHeader.value = false;
      focusNode.requestFocus();
      if (name != null) {
        unawaited(renameEntry(path, name));
      }
    }

    /// Runs [request], which removes [path] from [folder], for an entry of
    /// the parent column: when it is the folder shown, the tile goes to
    /// [folder] once it is gone.
    Future<void> removeFromParent(
      String path,
      String folder,
      FileOperationRequest request,
    ) async {
      final result = await runLeaving([path], request);
      if (result != null &&
          result.error == null &&
          !result.cancelled &&
          context.mounted &&
          holdsShown(path)) {
        update((s) => s.goTo(folder));
      }
    }

    Future<void> undo() async {
      final result = await tasks.undo();
      if (result != null && context.mounted) {
        selectLanded(result.landedPaths);
      }
    }

    void selectAll() {
      final list = entryList;
      if (list != null && list.isNotEmpty) {
        marked.value = {for (final entry in list) entry.path.path};
      }
    }

    /// A click with Ctrl adds or removes [entry]; with Shift, it marks the
    /// range from the anchor. Returns whether a modifier took the click.
    bool pickWithModifiers(FileEntry entry) {
      final keyboard = HardwareKeyboard.instance;
      final path = entry.path.path;
      if (keyboard.isControlPressed) {
        final next = marked.value.isEmpty
            ? {
                ...?(state.selectedPath == null ? null : [state.selectedPath!]),
              }
            : {...marked.value};
        if (!next.remove(path)) {
          next.add(path);
        }
        marked.value = next;
        anchor.value = path;
        update((s) => s.select(path));
        return true;
      }
      if (keyboard.isShiftPressed) {
        markRange(anchor.value ?? state.selectedPath ?? path, path);
        update((s) => s.select(path));
        return true;
      }
      return false;
    }

    void openEntry(FileEntry entry) {
      if (entry.isDirectory) {
        update((s) => s.goTo(entry.path.path));
      } else {
        unawaited(ref.read(fileOpenerProvider.notifier).openFile(entry.path));
      }
    }

    /// Opens [entry] from the keyboard: a folder is entered with its first
    /// entry selected once listed, for the keyboard to go on.
    void enterFromKeyboard(FileEntry entry) {
      if (entry.isDirectory) {
        selectFirstIn.value = entry.path.path;
      }
      openEntry(entry);
    }

    void toggleMark(FileEntry entry) {
      final path = entry.path.path;
      final next = {...marked.value};
      if (!next.remove(path)) {
        next.add(path);
      }
      marked.value = next;
      anchor.value = path;
      update((s) => s.select(path));
    }

    /// A long press picked [entry] up: the selection mode starts with it.
    void enterSelectionMode(FileEntry entry) {
      final path = entry.path.path;
      if (!selectionMode.value) {
        marked.value = {path};
        selectionMode.value = true;
      } else {
        marked.value = {...marked.value, path};
      }
      anchor.value = path;
      update((s) => s.select(path));
    }

    void leaveSelectionMode() {
      selectionMode.value = false;
      unmark(state.selectedPath);
    }

    /// What dragging [entry] carries: the picks it belongs to, else itself.
    FilesDragData dragDataFor(FileEntry entry, String directory) {
      final path = entry.path.path;
      final list = p.equals(directory, state.path)
          ? entryList ?? const <FileEntry>[]
          : const <FileEntry>[];
      final picked =
          list.isNotEmpty &&
          (marked.value.contains(path) || selectionMode.value);
      return FilesDragData(
        paths: picked
            ? [
                for (final other in list)
                  if (marked.value.contains(other.path.path) ||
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
      if (selectionMode.value) {
        leaveSelectionMode();
      }
      unawaited(
        run(
          FileTransferRequest(
            kind: filesDropKind(sources, folder),
            sources: sources,
            destination: folder,
          ),
        ),
      );
    }

    void tapCurrent(FileEntry entry, FilesLayout layout) {
      if (pressEndedRename.value) {
        pressEndedRename.value = false;
        return;
      }
      if (selectionMode.value) {
        toggleMark(entry);
        return;
      }
      if (pickWithModifiers(entry)) {
        return;
      }
      final hadMarks = marked.value.isNotEmpty;
      unmark(entry.path.path);
      if (entry.isDirectory) {
        update((s) => s.goTo(entry.path.path));
        return;
      }
      if (layout == FilesLayout.narrow) {
        update((s) => s.select(entry.path.path));
        previewOpen.value = true;
        return;
      }
      // A file is selected first; activating it again opens it.
      if (state.selectedPath == entry.path.path && !hadMarks) {
        openEntry(entry);
      } else {
        update((s) => s.select(entry.path.path));
      }
    }

    void tapParent(FileEntry entry) {
      if (pressEndedRename.value) {
        pressEndedRename.value = false;
        return;
      }
      // A sibling folder shows at once, at the same depth; a file makes the
      // parent the current folder with the file selected.
      if (entry.isDirectory) {
        update((s) => s.goTo(entry.path.path));
      } else if (filesParentOf(state.path, roots: roots) case final parent?) {
        update((s) => s.goTo(parent, select: entry.path.path));
      }
    }

    void moveSelection(int delta, {bool extend = false}) {
      if (entryList == null || entryList.isEmpty) {
        return;
      }
      String? origin;
      String? moved;
      update((current) {
        origin = current.selectedPath;
        final index = entryList.indexWhere(
          (entry) => entry.path.path == current.selectedPath,
        );
        final next = (index + delta).clamp(0, entryList.length - 1);
        moved = entryList[next].path.path;
        return current.select(moved);
      });
      final to = moved;
      if (to == null) {
        return;
      }
      if (extend) {
        markRange(anchor.value ?? origin ?? to, to);
      } else {
        unmark(to);
      }
    }

    KeyEventResult onKey(FocusNode node, KeyEvent event) {
      if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
        return KeyEventResult.ignored;
      }
      // The name being edited takes every key.
      if (renaming.value != null) {
        return KeyEventResult.ignored;
      }
      final key = event.logicalKey;
      final keyboard = HardwareKeyboard.instance;
      final control = keyboard.isControlPressed;
      final shift = keyboard.isShiftPressed;
      // The Places level only moves: no entry there is copied, renamed or
      // trashed, and nothing is made in it.
      if (inPlaces &&
          ((control && key != LogicalKeyboardKey.keyZ) ||
              (shift && key == LogicalKeyboardKey.insert) ||
              key == LogicalKeyboardKey.f2 ||
              key == LogicalKeyboardKey.delete)) {
        return KeyEventResult.ignored;
      }
      // An operation runs once per press, never on a key repeat.
      final press = event is KeyDownEvent;
      if (control && shift && key == LogicalKeyboardKey.keyN) {
        if (press) newFolder();
      } else if (control && key == LogicalKeyboardKey.keyA) {
        selectAll();
      } else if (control &&
          (key == LogicalKeyboardKey.keyC ||
              key == LogicalKeyboardKey.insert)) {
        if (press) copy(cut: false);
      } else if (control && key == LogicalKeyboardKey.keyX) {
        if (press && !trashed) copy(cut: true);
      } else if ((control && key == LogicalKeyboardKey.keyV) ||
          (shift && key == LogicalKeyboardKey.insert)) {
        if (press && !trashed) unawaited(paste());
      } else if (control && key == LogicalKeyboardKey.keyZ) {
        if (press) unawaited(undo());
      } else if (key == LogicalKeyboardKey.f2) {
        if (press && !trashed) startRename();
      } else if (key == LogicalKeyboardKey.delete) {
        if (press) trash();
      } else if (key == LogicalKeyboardKey.arrowDown) {
        moveSelection(1, extend: shift);
      } else if (key == LogicalKeyboardKey.arrowUp) {
        moveSelection(-1, extend: shift);
      } else if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.backspace) {
        // The keyboard keeps its place: on the folder it left.
        update((s) => s.up(roots: roots, selectLeft: true));
      } else if (key == LogicalKeyboardKey.arrowRight) {
        if (selected != null && selected.isDirectory) {
          enterFromKeyboard(selected);
        }
      } else if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        if (selected != null) {
          enterFromKeyboard(selected);
        }
      } else if (key == LogicalKeyboardKey.space && playbackKeys.hasPlayer) {
        // The video or song previewed plays or pauses, as in a player.
        if (press) playbackKeys.togglePlayback();
      } else if (key == LogicalKeyboardKey.escape && marked.value.isNotEmpty) {
        leaveSelectionMode();
      } else if (key == LogicalKeyboardKey.escape && previewOpen.value) {
        previewOpen.value = false;
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }

    /// The actions on [entry] shown in the preview's header: the selection
    /// bar's, for this one entry.
    List<_EntryAction> entryActions(FileEntry entry) {
      if (inPlaces) {
        return const [];
      }
      final l10n = context.l10n;
      final material = MaterialLocalizations.of(context);
      final path = entry.path.path;
      final copyAction = _EntryAction(
        material.copyButtonLabel,
        MdiIcons.contentCopy,
        () => copy(cut: false, paths: [path]),
      );
      if (inTrash) {
        return [
          _EntryAction(
            l10n.restore,
            MdiIcons.restore,
            () => removeFromFolder([path], FileRestoreRequest(paths: [path])),
          ),
          copyAction,
          _EntryAction(
            l10n.deleteForever,
            MdiIcons.deleteForeverOutline,
            () => removeFromFolder([
              path,
            ], FileDeleteForeverRequest(paths: [path])),
          ),
        ];
      }
      // A trashed folder's entries are only looked at and copied out.
      if (trashed) {
        return [copyAction];
      }
      return [
        _EntryAction(
          material.cutButtonLabel,
          MdiIcons.contentCut,
          () => copy(cut: true, paths: [path]),
        ),
        copyAction,
        _EntryAction(
          l10n.moveToTrash,
          MdiIcons.trashCanOutline,
          () => removeFromFolder([path], FileTrashRequest(paths: [path])),
        ),
      ];
    }

    /// Edits [entry]'s name in the preview's header; null when it cannot be
    /// renamed there.
    VoidCallback? renameInHeader(FileEntry entry) {
      if (inPlaces || trashed) {
        return null;
      }
      return () {
        unmark(entry.path.path);
        renamingInHeader.value = true;
        renaming.value = entry.path.path;
      };
    }

    // The name edited in the list, if it is there.
    final renamingInList = renamingInHeader.value ? null : renaming.value;

    void resizePreview(double fraction) =>
        update((s) => s.copyWith(previewFraction: fraction));
    void resetPreviewSize() => update((s) => s.copyWith(previewFraction: null));

    final menu = useMemoized(MenuController.new);
    final menuArea = useMemoized(GlobalKey.new);
    // The entry the context menu is for; null for the folder itself.
    final menuEntry = useState<FileEntry?>(null);
    // The parent folder when the menu is for an entry of the parent column:
    // its actions are for that entry, where it is.
    final menuFolder = useState<String?>(null);

    void openMenu(FileEntry? entry, Offset globalPosition) {
      if (inPlaces) {
        return;
      }
      menuFolder.value = null;
      if (entry != null && !selection().contains(entry.path.path)) {
        final path = entry.path.path;
        unmark(path);
        update((s) => s.select(path));
      }
      menuEntry.value = entry;
      final box = menuArea.currentContext?.findRenderObject();
      if (box is RenderBox) {
        menu.open(position: box.globalToLocal(globalPosition));
      }
    }

    // A right click in the parent column opens that entry's menu where it
    // is: the actions are for it, the selection and the folder shown stay.
    // The Places level has none.
    void openParentMenu(FileEntry entry, Offset globalPosition) {
      final parent = filesParentOf(state.path, roots: roots);
      if (parent == null || isFilesPseudoPath(parent)) {
        return;
      }
      menuFolder.value = parent;
      menuEntry.value = entry;
      final box = menuArea.currentContext?.findRenderObject();
      if (box is RenderBox) {
        menu.open(position: box.globalToLocal(globalPosition));
      }
    }

    List<Widget> menuItems() {
      final l10n = context.l10n;
      final material = MaterialLocalizations.of(context);
      final entry = menuEntry.value;
      // A parent column entry's menu acts on it alone, in its folder; the
      // shortcuts are the selection's, so it shows none.
      final parentFolder = menuFolder.value;
      final inParent = parentFolder != null && entry != null;
      final folder = parentFolder ?? state.path;
      final folderInTrash = isTrashFilesFolder(folder);
      final folderTrashed = isInTrashFiles(folder);
      List<String> targets() => inParent ? [entry.path.path] : selection();
      SingleActivator? key(SingleActivator activator) =>
          inParent ? null : activator;
      MenuItemButton item(
        String label,
        IconData icon,
        VoidCallback? onPressed, [
        SingleActivator? shortcut,
      ]) => MenuItemButton(
        leadingIcon: ShellIcon(icon),
        shortcut: shortcut == null ? null : key(shortcut),
        onPressed: onPressed,
        child: Text(label),
      );
      final copyItem = item(
        material.copyButtonLabel,
        MdiIcons.contentCopy,
        () => copy(cut: false, paths: targets()),
        const SingleActivator(LogicalKeyboardKey.keyC, control: true),
      );
      final pasteItem = item(
        material.pasteButtonLabel,
        MdiIcons.contentPaste,
        () => unawaited(paste(into: folder)),
        const SingleActivator(LogicalKeyboardKey.keyV, control: true),
      );
      void trashTargets() {
        if (!inParent) {
          trash();
          return;
        }
        final path = entry.path.path;
        unawaited(
          removeFromParent(
            path,
            folder,
            folderInTrash
                ? FileDeleteForeverRequest(paths: [path])
                : FileTrashRequest(paths: [path]),
          ),
        );
      }

      void restoreTargets() {
        if (!inParent) {
          restore();
          return;
        }
        final path = entry.path.path;
        unawaited(
          removeFromParent(path, folder, FileRestoreRequest(paths: [path])),
        );
      }

      void renameTarget() {
        if (inParent) {
          renaming.value = entry.path.path;
          renamingInHeader.value = false;
        } else {
          startRename();
        }
      }

      final single = inParent || selection().length <= 1;
      if (folderTrashed && !folderInTrash) {
        // A trashed folder's contents are only looked at and copied out.
        if (entry == null) {
          return [
            item(
              material.selectAllButtonLabel,
              MdiIcons.selectAll,
              selectAll,
              const SingleActivator(LogicalKeyboardKey.keyA, control: true),
            ),
          ];
        }
        return [
          if (single)
            item(l10n.open, MdiIcons.openInNew, () => openEntry(entry)),
          copyItem,
        ];
      }
      if (folderInTrash) {
        if (entry == null) {
          return [
            item(l10n.emptyTrash, MdiIcons.trashCanOutline, emptyTrash),
            item(
              material.selectAllButtonLabel,
              MdiIcons.selectAll,
              selectAll,
              const SingleActivator(LogicalKeyboardKey.keyA, control: true),
            ),
          ];
        }
        return [
          item(l10n.restore, MdiIcons.restore, restoreTargets),
          copyItem,
          const Divider(),
          item(
            l10n.deleteForever,
            MdiIcons.deleteForeverOutline,
            trashTargets,
            const SingleActivator(LogicalKeyboardKey.delete),
          ),
        ];
      }
      if (entry == null) {
        return [
          item(
            l10n.newFolder,
            MdiIcons.folderPlusOutline,
            newFolder,
            const SingleActivator(
              LogicalKeyboardKey.keyN,
              control: true,
              shift: true,
            ),
          ),
          pasteItem,
          const Divider(),
          item(
            material.selectAllButtonLabel,
            MdiIcons.selectAll,
            selectAll,
            const SingleActivator(LogicalKeyboardKey.keyA, control: true),
          ),
          item(
            l10n.undo,
            MdiIcons.undo,
            canUndo ? () => unawaited(undo()) : null,
            const SingleActivator(LogicalKeyboardKey.keyZ, control: true),
          ),
        ];
      }
      return [
        if (single) item(l10n.open, MdiIcons.openInNew, () => openEntry(entry)),
        if (single) const Divider(),
        item(
          material.cutButtonLabel,
          MdiIcons.contentCut,
          () => copy(cut: true, paths: targets()),
          const SingleActivator(LogicalKeyboardKey.keyX, control: true),
        ),
        copyItem,
        pasteItem,
        const Divider(),
        if (single)
          item(
            l10n.rename,
            MdiIcons.renameOutline,
            renameTarget,
            const SingleActivator(LogicalKeyboardKey.f2),
          ),
        item(
          l10n.moveToTrash,
          MdiIcons.trashCanOutline,
          trashTargets,
          const SingleActivator(LogicalKeyboardKey.delete),
        ),
      ];
    }

    final rowExtent = isTouch.value
        ? filesTouchRowExtent
        : filesPointerRowExtent;
    final animate = !MediaQuery.disableAnimationsOf(context);

    return MediaPlaybackScope(
      keys: playbackKeys,
      child: Focus(
        focusNode: focusNode,
        onKeyEvent: onKey,
        child: Listener(
          onPointerDown: (event) {
            isTouch.value = event.kind == PointerDeviceKind.touch;
            // A press in the name being edited places the cursor there.
            if (FilesRenameField.pressedInside(event)) {
              return;
            }
            pressEndedRename.value = renaming.value != null;
            focusNode.requestFocus();
          },
          child: Material(
            color: Theme.of(context).colorScheme.surface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (selectionMode.value)
                  _SelectionBar(
                    count: marked.value.length,
                    onClose: leaveSelectionMode,
                    onSelectAll: selectAll,
                    onCut: trashed ? null : () => copy(cut: true),
                    onCopy: () => copy(cut: false),
                    onRestore: inTrash ? restore : null,
                    inTrash: inTrash,
                    onRename: marked.value.length == 1 && !trashed
                        ? () {
                            selectionMode.value = false;
                            startRename();
                          }
                        : null,
                    onTrash: trash,
                  )
                else
                  _FilesToolbar(
                    state: state,
                    onNavigate: update,
                    roots: roots,
                    onEmptyTrash: inTrash && (entryList?.isNotEmpty ?? false)
                        ? emptyTrash
                        : null,
                    touch: isTouch.value,
                  ),
                const Divider(height: 1),
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      LayoutBuilder(
                        key: menuArea,
                        builder: (context, constraints) {
                          final layout = filesLayoutFor(constraints.maxWidth);
                          final currentColumn = _EntryColumn(
                            key: ValueKey(('current', state.path)),
                            path: state.path,
                            entries: entries,
                            highlightedPath: state.selectedPath,
                            markedPaths: marked.value,
                            leavingPaths: leaving.value,
                            renamingPath: renamingInList,
                            onRenameDone: finishRename,
                            onSecondaryTap: openMenu,
                            selectionMode: selectionMode.value,
                            dragDataFor: trashed || inPlaces
                                ? null
                                : (entry) => dragDataFor(entry, state.path),
                            onLongPress: inPlaces ? null : enterSelectionMode,
                            onDrop: trashed || inPlaces ? null : dropInto,
                            onSpringLoad: (entry) =>
                                update((s) => s.goTo(entry.path.path)),
                            rowExtent: rowExtent,
                            initialScrollOffset: state.scrollOffset,
                            onScrolled: (offset) =>
                                update((s) => s.scrolledTo(offset)),
                            onTap: (entry) => tapCurrent(entry, layout),
                          );
                          final preview = _PreviewPane(
                            // A folder entered shows nothing selected: the
                            // preview is then the folder's own content.
                            entry:
                                selected ??
                                (inPlaces
                                    ? null
                                    : FileEntry(
                                        name: filesFolderLabel(
                                          state.path,
                                          rootPlaces,
                                        ),
                                        path: current,
                                        isDirectory: true,
                                        size: 0,
                                      )),
                            selectionCount: marked.value.length,
                            // The folder shown itself has none: it is acted
                            // on from where it is listed.
                            actions: selected == null
                                ? const []
                                : entryActions(selected),
                            onRename: selected == null
                                ? null
                                : renameInHeader(selected),
                            renaming:
                                renamingInHeader.value &&
                                selected != null &&
                                renaming.value == selected.path.path,
                            onRenameDone: (name) {
                              if (renaming.value case final path?) {
                                finishRename(path, name);
                              }
                            },
                            onOpen: openEntry,
                            onDrop: dropInto,
                            onNavigate: (path, {select}) =>
                                update((s) => s.goTo(path, select: select)),
                            onClose: layout == FilesLayout.narrow
                                ? () => previewOpen.value = false
                                : null,
                          );
                          return switch (layout) {
                            FilesLayout.narrow => Stack(
                              fit: StackFit.expand,
                              children: [
                                _SlidingPanes(
                                  path: state.path,
                                  direction: direction,
                                  animate: animate,
                                  child: currentColumn,
                                ),
                                _PreviewSheet(
                                  open:
                                      previewOpen.value &&
                                      selected != null &&
                                      !selected.isDirectory,
                                  animate: animate,
                                  child: preview,
                                ),
                              ],
                            ),
                            FilesLayout.medium => FilesSplit(
                              fraction: state.previewFraction,
                              minStartWidth: 240,
                              onChanged: resizePreview,
                              onReset: resetPreviewSize,
                              start: _SlidingPanes(
                                path: state.path,
                                direction: direction,
                                animate: animate,
                                child: currentColumn,
                              ),
                              end: preview,
                            ),
                            FilesLayout.wide => FilesSplit(
                              fraction: state.previewFraction,
                              minStartWidth: 420,
                              onChanged: resizePreview,
                              onReset: resetPreviewSize,
                              end: preview,
                              start: _SlidingPanes(
                                path: state.path,
                                direction: direction,
                                animate: animate,
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      flex: 2,
                                      child: _ParentColumn(
                                        path: state.path,
                                        roots: roots,
                                        rowExtent: rowExtent,
                                        onTap: tapParent,
                                        onSecondaryTap: openParentMenu,
                                        renamingPath: renamingInList,
                                        onRenameDone: finishRename,
                                        leavingPaths: leaving.value,
                                        dragDataFor: dragDataFor,
                                        onDrop: dropInto,
                                        onSpringLoad: (entry) => update(
                                          (s) => s.goTo(entry.path.path),
                                        ),
                                      ),
                                    ),
                                    const VerticalDivider(width: 1),
                                    Expanded(flex: 3, child: currentColumn),
                                  ],
                                ),
                              ),
                            ),
                          };
                        },
                      ),
                      // The menu's anchor is a point at the area's corner, not
                      // the area: a press anywhere in the columns is outside
                      // the menu, so it closes it (and does nothing else).
                      Positioned(
                        left: 0,
                        top: 0,
                        child: MenuAnchor(
                          controller: menu,
                          consumeOutsideTap: true,
                          onClose: () {
                            if (renaming.value == null) {
                              focusNode.requestFocus();
                            }
                          },
                          menuChildren: menuItems(),
                          child: const SizedBox.shrink(),
                        ),
                      ),
                    ],
                  ),
                ),
                FilesTaskBar(
                  windowId: windowId,
                  onUndo: canUndo ? () => unawaited(undo()) : null,
                  onPaste: trashed || inPlaces
                      ? null
                      : () => unawaited(paste()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The entries of [directory], filtered and sorted by the view options.
/// How the folder at [path] is named on its own: a root by its place's name
/// (*Home*, *Trash*, a bookmark's label), any other by its own.
String filesFolderLabel(String path, List<FilesPlace> roots) {
  for (final root in roots) {
    if (p.equals(root.path, path)) {
      return root.name;
    }
  }
  return path == '/' ? '/' : p.basename(path);
}

AsyncValue<List<FileEntry>> sortedEntriesOf(
  WidgetRef ref,
  DirectoryPath directory,
) {
  // The Places level lists the roots, in their order.
  if (directory.path == filesPlacesPath) {
    return AsyncValue.data([
      for (final place in ref.watch(filesPlacesLevelProvider))
        FileEntry(
          name: place.name,
          path: DirectoryPath(place.path),
          isDirectory: true,
          size: 0,
        ),
    ]);
  }
  // A volume being mounted has nothing to list yet.
  if (isFilesPseudoPath(directory.path)) {
    return const AsyncValue.loading();
  }
  final settings = ref.watch(fileExplorerSettingsProvider);
  return ref
      .watch(directoryListingProvider(directory))
      .whenData(
        (entries) => filterAndSortFileEntries(
          entries,
          filterText: '',
          settings: settings,
        ),
      );
}

FileEntry? _entryAt(List<FileEntry> entryList, String? path) {
  if (path == null) {
    return null;
  }
  for (final entry in entryList) {
    if (entry.path.path == path) {
      return entry;
    }
  }
  return null;
}

/// Up, the breadcrumb and the view options.
class _FilesToolbar extends StatelessWidget {
  const _FilesToolbar({
    required this.state,
    required this.onNavigate,
    required this.roots,
    required this.touch,
    this.onEmptyTrash,
  });

  final FilesNativeState state;
  final void Function(FilesNativeState Function(FilesNativeState)) onNavigate;

  /// The roots whose parent is the Places level.
  final Set<String> roots;
  final bool touch;

  /// Shown in a trash that holds something.
  final VoidCallback? onEmptyTrash;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final density = touch ? VisualDensity.standard : VisualDensity.compact;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          IconButton(
            visualDensity: density,
            tooltip: l10n.up,
            onPressed: filesParentOf(state.path, roots: roots) == null
                ? null
                : () => onNavigate((s) => s.up(roots: roots)),
            icon: const ShellIcon(MdiIcons.arrowUp),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FileBreadcrumb(
              path: DirectoryPath(state.path),
              onOpenDirectory: (path) => onNavigate((s) => s.goTo(path.path)),
            ),
          ),
          const SizedBox(width: 8),
          if (onEmptyTrash case final onEmptyTrash?) ...[
            TextButton.icon(
              onPressed: onEmptyTrash,
              icon: const ShellIcon(MdiIcons.deleteForeverOutline),
              label: Text(l10n.emptyTrash),
            ),
            const SizedBox(width: 8),
          ],
          const FileViewOptionsButton(),
        ],
      ),
    );
  }
}

/// The toolbar of the touch selection mode: how many entries are picked,
/// and what can be done with them.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.onClose,
    required this.onSelectAll,
    required this.onCopy,
    required this.onTrash,
    this.onCut,
    this.onRename,
    this.onRestore,
    this.inTrash = false,
  });

  final int count;
  final VoidCallback onClose;
  final VoidCallback onSelectAll;
  final VoidCallback? onCut;
  final VoidCallback onCopy;
  final VoidCallback onTrash;
  final VoidCallback? onRename;
  final VoidCallback? onRestore;

  /// In a trash, the entries delete for good.
  final bool inTrash;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final material = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    IconButton action(String tooltip, IconData icon, VoidCallback onPressed) =>
        IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          icon: ShellIcon(icon),
        );
    return ColoredBox(
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          children: [
            action(l10n.close, MdiIcons.close, onClose),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.selectedItemsCount(count),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
            ),
            action(
              material.selectAllButtonLabel,
              MdiIcons.selectAll,
              onSelectAll,
            ),
            if (onRestore case final onRestore?)
              action(l10n.restore, MdiIcons.restore, onRestore),
            if (onCut case final onCut?)
              action(material.cutButtonLabel, MdiIcons.contentCut, onCut),
            action(material.copyButtonLabel, MdiIcons.contentCopy, onCopy),
            if (onRename case final onRename?)
              action(l10n.rename, MdiIcons.renameOutline, onRename),
            if (inTrash)
              action(l10n.deleteForever, MdiIcons.deleteForeverOutline, onTrash)
            else
              action(l10n.moveToTrash, MdiIcons.trashCanOutline, onTrash),
          ],
        ),
      ),
    );
  }
}

/// Slides [child] in and out when [path] changes: deeper folders come in from
/// the right, shallower ones from the left, and a folder at the same depth (a
/// sibling) replaces it in place.
class _SlidingPanes extends StatelessWidget {
  const _SlidingPanes({
    required this.path,
    required this.direction,
    required this.animate,
    required this.child,
  });

  final String path;
  final FilesNavigationDirection direction;
  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final key = ValueKey(path);
    final sign = switch (direction) {
      FilesNavigationDirection.forward => 1.0,
      FilesNavigationDirection.backward => -1.0,
      FilesNavigationDirection.none => 0.0,
    };
    return ClipRect(
      child: AnimatedSwitcher(
        // Always the same: a pane keeps the duration it came in with for its
        // way out, so a pane shown without a slide (the first one, a sibling)
        // would otherwise vanish at once when the next folder slides in.
        duration: animate ? filesSlideDuration : Duration.zero,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (current, previous) =>
            Stack(fit: StackFit.expand, children: [...previous, ?current]),
        // A new closure on every build: the switcher then rebuilds the
        // outgoing pane's transition too, so it leaves in the direction of
        // this navigation rather than the one it came in with.
        transitionBuilder: (pane, animation) {
          final incoming = pane.key == key;
          if (sign == 0) {
            // Same depth: the contents change in place, nothing slides.
            return incoming ? pane : const SizedBox.shrink();
          }
          final begin = Offset(incoming ? sign * 0.35 : -sign * 0.35, 0);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween(
                begin: begin,
                end: Offset.zero,
              ).animate(animation),
              child: pane,
            ),
          );
        },
        child: KeyedSubtree(key: key, child: child),
      ),
    );
  }
}

/// The narrow layout's preview: full-tile, sliding in over the list.
class _PreviewSheet extends StatelessWidget {
  const _PreviewSheet({
    required this.open,
    required this.animate,
    required this.child,
  });

  final bool open;
  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !open,
      child: AnimatedSlide(
        offset: open ? Offset.zero : const Offset(1, 0),
        duration: animate ? filesSlideDuration : Duration.zero,
        curve: Curves.easeOutCubic,
        child: AnimatedOpacity(
          opacity: open ? 1 : 0,
          duration: animate ? filesSlideDuration : Duration.zero,
          child: Material(
            color: Theme.of(context).colorScheme.surface,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// The parent folder, as narrower context: the current folder is highlighted
/// in it.
class _ParentColumn extends ConsumerWidget {
  const _ParentColumn({
    required this.path,
    required this.roots,
    required this.rowExtent,
    required this.onTap,
    this.onSecondaryTap,
    this.renamingPath,
    this.onRenameDone,
    this.leavingPaths = const {},
    this.dragDataFor,
    this.onDrop,
    this.onSpringLoad,
  });

  final String path;

  /// The entries an operation is taking out of their folder.
  final Set<String> leavingPaths;

  /// The entry whose name is edited in place, when it is one of these.
  final String? renamingPath;
  final void Function(String path, String? name)? onRenameDone;

  /// The roots whose parent is the Places level.
  final Set<String> roots;
  final double rowExtent;
  final ValueChanged<FileEntry> onTap;

  /// Opens the context menu for an entry of the parent folder.
  final void Function(FileEntry entry, Offset globalPosition)? onSecondaryTap;
  final FilesDragData Function(FileEntry entry, String directory)? dragDataFor;
  final void Function(FilesDragData data, String folder)? onDrop;
  final ValueChanged<FileEntry>? onSpringLoad;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final parent = filesParentOf(path, roots: roots);
    if (parent == null) {
      return const SizedBox.shrink();
    }
    final entries = sortedEntriesOf(ref, DirectoryPath(parent));
    // The places are roots to go to, not entries to move.
    final places = isFilesPseudoPath(parent);
    // Neither are they, nor the trash's contents, dragged or dropped on.
    final fixed = places || isInTrashFiles(parent);
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: _EntryColumn(
        key: ValueKey(('parent', parent)),
        path: parent,
        entries: entries,
        highlightedPath: path,
        rowExtent: rowExtent,
        compact: true,
        onTap: onTap,
        renamingPath: renamingPath,
        onRenameDone: onRenameDone,
        leavingPaths: leavingPaths,
        // Beside the entries, a right click is for no entry: nothing.
        onSecondaryTap: onSecondaryTap == null || places
            ? null
            : (entry, position) {
                if (entry != null) {
                  onSecondaryTap!(entry, position);
                }
              },
        dragDataFor: dragDataFor == null || fixed
            ? null
            : (entry) => dragDataFor!(entry, parent),
        onDrop: fixed ? null : onDrop,
        onSpringLoad: onSpringLoad,
      ),
    );
  }
}

/// One folder's entries as a list, the [highlightedPath] entry filled and
/// kept in view.
class _EntryColumn extends HookConsumerWidget {
  const _EntryColumn({
    required this.path,
    required this.entries,
    required this.highlightedPath,
    required this.rowExtent,
    required this.onTap,
    this.markedPaths = const {},
    this.leavingPaths = const {},
    this.renamingPath,
    this.onRenameDone,
    this.onSecondaryTap,
    this.selectionMode = false,
    this.dragDataFor,
    this.onLongPress,
    this.onDrop,
    this.onSpringLoad,
    this.initialScrollOffset = 0,
    this.onScrolled,
    this.compact = false,
    super.key,
  });

  /// The folder listed.
  final String path;
  final AsyncValue<List<FileEntry>> entries;
  final String? highlightedPath;
  final double rowExtent;
  final ValueChanged<FileEntry> onTap;

  /// The entries picked besides the highlighted one.
  final Set<String> markedPaths;

  /// The entries an operation is taking out of the folder: dimmed, and
  /// past clicking, until they go.
  final Set<String> leavingPaths;

  /// The entry whose name is edited in place.
  final String? renamingPath;
  final void Function(String path, String? name)? onRenameDone;

  /// Opens the context menu, for an entry or (null) for the folder.
  final void Function(FileEntry? entry, Offset globalPosition)? onSecondaryTap;

  /// The touch selection mode: check boxes on the rows.
  final bool selectionMode;

  /// What dragging an entry carries; null for entries that cannot be dragged.
  final FilesDragData Function(FileEntry entry)? dragDataFor;

  /// A long press picked an entry up.
  final ValueChanged<FileEntry>? onLongPress;

  /// Takes entries dropped into a folder: one of the rows, or the folder
  /// listed itself.
  final void Function(FilesDragData data, String folder)? onDrop;

  /// A drag hovered a folder row long enough to open it.
  final ValueChanged<FileEntry>? onSpringLoad;
  final double initialScrollOffset;
  final ValueChanged<double>? onScrolled;

  /// Context columns leave the details out.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = useScrollController(
      initialScrollOffset: initialScrollOffset,
    );
    final showDetails = ref.watch(
      fileExplorerSettingsProvider.select((settings) => settings.showDetails),
    );
    final entryList = entries.value;
    final extent = showDetails && !compact ? rowExtent + 16 : rowExtent;
    final index = entryList?.indexWhere(
      (entry) => entry.path.path == highlightedPath,
    );

    // Keep the highlighted entry in view, so the keyboard never moves the
    // selection off screen.
    useEffect(() {
      if (index == null || index < 0) {
        return null;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!controller.hasClients) {
          return;
        }
        final position = controller.position;
        final top = index * extent;
        final bottom = top + extent;
        final viewTop = position.pixels;
        final viewBottom = viewTop + position.viewportDimension;
        if (top < viewTop) {
          controller.jumpTo(top);
        } else if (bottom > viewBottom) {
          controller.jumpTo(
            (bottom - position.viewportDimension).clamp(
              0,
              position.maxScrollExtent,
            ),
          );
        }
      });
      return null;
    }, [index, extent]);

    final onSecondaryTap = this.onSecondaryTap;
    final dragDataFor = this.dragDataFor;
    final onDrop = this.onDrop;
    final l10n = context.l10n;
    var list = entries.when(
      skipLoadingOnReload: true,
      data: (entryList) => entryList.isEmpty
          ? const FileEmptyDirectory(isFiltered: false)
          : NotificationListener<ScrollEndNotification>(
              onNotification: (notification) {
                onScrolled?.call(notification.metrics.pixels);
                return false;
              },
              child: ListView.builder(
                controller: controller,
                itemExtent: extent,
                itemCount: entryList.length,
                itemBuilder: (context, index) {
                  final entry = entryList[index];
                  final path = entry.path.path;
                  final picked = markedPaths.contains(path);
                  Widget row = _EntryRow(
                    entry: entry,
                    highlighted: selectionMode
                        ? picked
                        : path == highlightedPath || picked,
                    checked: selectionMode ? picked : null,
                    showDetails: showDetails && !compact,
                    onTap: () => onTap(entry),
                    onSecondaryTap: onSecondaryTap == null
                        ? null
                        : (position) => onSecondaryTap(entry, position),
                    onRenameDone: path == renamingPath
                        ? (name) => onRenameDone?.call(path, name)
                        : null,
                  );
                  if (dragDataFor != null && path != renamingPath) {
                    final data = dragDataFor(entry);
                    row = FilesDraggable(
                      data: data,
                      label: data.paths.length == 1
                          ? p.basename(data.paths.single)
                          : l10n.itemCount(data.paths.length),
                      icon: filesDragIcon(
                        data.paths,
                        isDirectory: entry.isDirectory,
                      ),
                      onLongPressStart: onLongPress == null
                          ? null
                          : () => onLongPress!(entry),
                      child: row,
                    );
                  }
                  if (entry.isDirectory && onDrop != null) {
                    row = FilesDropTarget(
                      folder: path,
                      onDrop: onDrop,
                      onSpringLoad: onSpringLoad == null
                          ? null
                          : () => onSpringLoad!(entry),
                      child: row,
                    );
                  }
                  final isLeaving = leavingPaths.contains(path);
                  return IgnorePointer(
                    ignoring: isLeaving,
                    child: AnimatedOpacity(
                      opacity: isLeaving ? 0.4 : 1,
                      duration: const Duration(milliseconds: 150),
                      child: row,
                    ),
                  );
                },
              ),
            ),
      error: (error, _) =>
          FileDirectoryError(path: DirectoryPath(path), error: error),
      loading: () => const Center(child: CircularProgressIndicator()),
    );
    if (onDrop != null) {
      // Beside the folder rows, a drop lands in the folder listed: from
      // another tile, or from the parent column into the current folder.
      list = FilesDropTarget(folder: path, onDrop: onDrop, child: list);
    }
    if (onSecondaryTap == null) {
      return list;
    }
    // A click beside the entries is for the folder itself.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (details) =>
          onSecondaryTap(null, details.globalPosition),
      child: list,
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    required this.entry,
    required this.highlighted,
    required this.showDetails,
    required this.onTap,
    this.checked,
    this.onSecondaryTap,
    this.onRenameDone,
  });

  final FileEntry entry;
  final bool highlighted;

  /// In the selection mode, whether the entry is picked; null otherwise.
  final bool? checked;
  final bool showDetails;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onSecondaryTap;

  /// Set while the name is edited in place: the new name, or null to keep
  /// it.
  final ValueChanged<String?>? onRenameDone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final nameColor = highlighted
        ? colorScheme.onPrimaryContainer
        : colorScheme.onSurface;
    final nameStyle = theme.textTheme.bodyMedium?.copyWith(
      color: entry.isHidden ? nameColor.withValues(alpha: 0.6) : nameColor,
    );
    final onRenameDone = this.onRenameDone;
    final Widget name = onRenameDone != null
        ? FilesRenameField(
            name: entry.name,
            isDirectory: entry.isDirectory,
            onDone: onRenameDone,
            style: theme.textTheme.bodyMedium,
          )
        : Text(
            entry.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: nameStyle,
          );
    return Material(
      color: highlighted ? colorScheme.primaryContainer : Colors.transparent,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        canRequestFocus: false,
        // Inert while the name is edited: a click is for the field.
        onTap: onRenameDone == null ? onTap : null,
        onSecondaryTapUp: onSecondaryTap == null || onRenameDone != null
            ? null
            : (details) => onSecondaryTap!(details.globalPosition),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              if (checked case final checked?)
                IgnorePointer(
                  child: Checkbox(value: checked, onChanged: (_) {}),
                ),
              FilesEntryIcon(entry: entry, isDimmed: entry.isHidden),
              const SizedBox(width: 12),
              Expanded(
                child: !showDetails || onRenameDone != null
                    ? name
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          name,
                          const SizedBox(height: 2),
                          FileEntryDetails(
                            entry: entry,
                            modifiedLabel: entry.modified == null
                                ? null
                                : formatModifiedDate(
                                    entry.modified!,
                                    now: DateTime.now(),
                                    locale: Localizations.localeOf(
                                      context,
                                    ).toString(),
                                  ),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: highlighted
                                  ? colorScheme.onPrimaryContainer.withValues(
                                      alpha: 0.6,
                                    )
                                  : colorScheme.onSurfaceVariant.withValues(
                                      alpha: 0.7,
                                    ),
                            ),
                          ),
                        ],
                      ),
              ),
              if (entry.isDirectory) const ShellIcon(MdiIcons.chevronRight),
            ],
          ),
        ),
      ),
    );
  }
}

/// The selected entry: a file's content preview with an Open action, or a
/// folder as a mosaic of what it holds, so it never reads as a third list.
class _PreviewPane extends StatelessWidget {
  const _PreviewPane({
    required this.entry,
    required this.selectionCount,
    required this.actions,
    required this.onOpen,
    required this.onDrop,
    required this.onNavigate,
    required this.renaming,
    required this.onRenameDone,
    this.onRename,
    this.onClose,
  });

  final FileEntry? entry;

  /// How many entries are picked: past one, they are counted rather than
  /// one of them previewed.
  final int selectionCount;

  /// What can be done to the entry, in the header beside Open.
  final List<_EntryAction> actions;

  /// Edits the entry's name in the header: the pencil by it; null when it
  /// cannot be renamed.
  final VoidCallback? onRename;

  /// Whether the name is edited in the header, until [onRenameDone] tells
  /// the new name (null when given up).
  final bool renaming;
  final ValueChanged<String?> onRenameDone;
  final ValueChanged<FileEntry> onOpen;

  /// Takes entries dropped on a folder's mosaic: into that folder.
  final void Function(FilesDragData data, String folder) onDrop;
  final void Function(String path, {String? select}) onNavigate;

  /// Closes a full-tile preview (the narrow layout).
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final entry = this.entry;
    final theme = Theme.of(context);
    if (selectionCount > 1) {
      return Center(
        child: Text(
          context.l10n.selectedItemsCount(selectionCount),
          style: theme.textTheme.titleMedium,
        ),
      );
    }
    // The content changes in place: no fade between entries.
    return entry == null
        ? const SizedBox.expand()
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
                    child: Row(
                      children: [
                        if (onClose != null)
                          IconButton(
                            tooltip: context.l10n.close,
                            onPressed: onClose,
                            icon: const ShellIcon(MdiIcons.arrowLeft),
                          )
                        else
                          const SizedBox(width: 8),
                        FilesEntryIcon(entry: entry),
                        const SizedBox(width: 12),
                        Expanded(
                          child: renaming
                              ? FilesRenameField(
                                  name: entry.name,
                                  isDirectory: entry.isDirectory,
                                  onDone: onRenameDone,
                                  style: theme.textTheme.titleMedium,
                                )
                              : Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        entry.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.titleMedium,
                                      ),
                                    ),
                                    if (onRename case final onRename?) ...[
                                      const SizedBox(width: 6),
                                      IconButton(
                                        tooltip: context.l10n.rename,
                                        visualDensity: VisualDensity.compact,
                                        onPressed: onRename,
                                        icon: const ShellIcon(
                                          MdiIcons.pencilOutline,
                                          size: 18,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                        ),
                        _HeaderActions(
                          // Rebuilt for each entry: no menu left open on the
                          // last one.
                          key: ValueKey(entry.path),
                          actions: actions,
                          // What the name (at least a few words of it), the
                          // icons and Open leave.
                          room:
                              width -
                              (onClose != null ? 48 : 8) -
                              36 -
                              _nameLeastWidth -
                              (onRename != null ? _pencilWidth : 0) -
                              (entry.isDirectory ? 0 : _openButtonWidth) -
                              20,
                        ),
                        if (!entry.isDirectory)
                          FilledButton.icon(
                            onPressed: () => onOpen(entry),
                            icon: const ShellIcon(MdiIcons.openInNew),
                            label: Text(context.l10n.open),
                          ),
                      ],
                    ),
                  );
                },
              ),
              // The content on the pane itself: no inset frame around it.
              Expanded(
                child: entry.isDirectory
                    ? FilesDropTarget(
                        folder: entry.path.path,
                        onDrop: onDrop,
                        borderRadius: BorderRadius.circular(12),
                        child: _FolderMosaic(
                          folder: entry.path,
                          onNavigate: onNavigate,
                        ),
                      )
                    : FilePreviewView(path: entry.path),
              ),
            ],
          );
  }
}

/// A folder's first entries as pictures (an image, a video's frame, a PDF's
/// first page, else a large icon) and names, then "+N": a glance at what it
/// holds. A tile enters the folder in one click.
class _FolderMosaic extends HookConsumerWidget {
  const _FolderMosaic({required this.folder, required this.onNavigate});

  final DirectoryPath folder;
  final void Function(String path, {String? select}) onNavigate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = sortedEntriesOf(ref, folder);
    final theme = Theme.of(context);
    return entries.when(
      skipLoadingOnReload: true,
      data: (entryList) {
        if (entryList.isEmpty) {
          return const FileEmptyDirectory(isFiltered: false);
        }
        final shown = entryList.take(filesMosaicLimit).toList();
        final more = entryList.length - shown.length;
        return GridView.extent(
          padding: const EdgeInsets.all(12),
          maxCrossAxisExtent: 152,
          // The picture about square, two lines of name under it.
          childAspectRatio: 0.78,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          children: [
            for (final entry in shown)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                canRequestFocus: false,
                onTap: () => entry.isDirectory
                    ? onNavigate(entry.path.path)
                    : onNavigate(folder.path, select: entry.path.path),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Column(
                    children: [
                      // The room the name leaves: about square.
                      Expanded(child: _EntryThumbnail(entry: entry)),
                      const SizedBox(height: 6),
                      Text(
                        entry.name,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            if (more > 0)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                canRequestFocus: false,
                onTap: () => onNavigate(folder.path),
                child: Center(
                  child: Text(
                    context.l10n.moreItemsCount(more),
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
      error: (error, _) => const SizedBox.shrink(),
      loading: () => const Center(child: CircularProgressIndicator()),
    );
  }
}

/// An entry's picture in a folder's grid: its thumbnail once made, its icon
/// meanwhile or when it has none.
class _EntryThumbnail extends ConsumerWidget {
  const _EntryThumbnail({required this.entry});

  final FileEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final icon = Center(
      child: FilesEntryIcon(entry: entry, size: 56, isDimmed: entry.isHidden),
    );
    if (entry.isDirectory) {
      return icon;
    }
    final thumbnail = ref.watch(fileThumbnailProvider(entry.path)).value;
    return LayoutBuilder(
      builder: (context, constraints) {
        final pixels =
            (constraints.biggest.shortestSide *
                    MediaQuery.devicePixelRatioOf(context))
                .round()
                .clamp(1, 1024);
        final picture = switch (thumbnail) {
          ImageFileThumbnail(:final path, :final isPage) => Image(
            // Decoded small, its aspect kept: within the square for a page,
            // within twice it for a picture so its short side still covers.
            image: ResizeImage(
              FileImage(File(path)),
              width: isPage ? pixels : pixels * 2,
              height: isPage ? pixels : pixels * 2,
              policy: ResizeImagePolicy.fit,
            ),
            // A page whole, a picture filling its square.
            fit: isPage ? BoxFit.contain : BoxFit.cover,
            errorBuilder: (context, error, stackTrace) => icon,
          ),
          SvgFileThumbnail(:final path) => Padding(
            padding: const EdgeInsets.all(8),
            child: SvgPicture(
              NormalizingSvgFileLoader(File(path)),
              renderingStrategy: RenderingStrategy.raster,
            ),
          ),
          null => null,
        };
        if (picture == null) {
          return icon;
        }
        return Opacity(
          opacity: entry.isHidden ? 0.5 : 1,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: picture,
          ),
        );
      },
    );
  }
}

/// The least of the previewed entry's name shown beside its actions.
const _nameLeastWidth = 96.0;

/// The rename pencil by the name, and the space before it.
const _pencilWidth = 46.0;

/// The size of the header's action icons: smaller than the title's line.
const _actionIconSize = 20.0;

/// About the width of the Open button.
const _openButtonWidth = 112.0;

/// An action on the previewed entry.
class _EntryAction {
  const _EntryAction(this.label, this.icon, this.onPressed);

  final String label;
  final IconData icon;
  final VoidCallback onPressed;
}

/// The previewed entry's [actions] as icon buttons, as many as the header
/// leaves room for; the others in a menu behind a last button.
class _HeaderActions extends StatelessWidget {
  const _HeaderActions({required this.actions, required this.room, super.key});

  final List<_EntryAction> actions;

  /// The width the buttons may take.
  final double room;

  /// The width of an icon button.
  static const _buttonWidth = 40.0;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) {
      return const SizedBox.shrink();
    }
    var inline = (room.clamp(0, 1000) / _buttonWidth).floor();
    if (inline < actions.length) {
      // One place for the menu's button.
      inline = (inline - 1).clamp(0, actions.length);
    }
    final shown = actions.take(inline);
    final folded = actions.skip(inline).toList();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final action in shown)
          IconButton(
            tooltip: action.label,
            visualDensity: VisualDensity.compact,
            onPressed: action.onPressed,
            icon: ShellIcon(action.icon, size: _actionIconSize),
          ),
        if (folded.isNotEmpty)
          MenuAnchor(
            menuChildren: [
              for (final action in folded)
                MenuItemButton(
                  leadingIcon: ShellIcon(action.icon),
                  onPressed: action.onPressed,
                  child: Text(action.label),
                ),
            ],
            builder: (context, controller, _) => IconButton(
              tooltip: context.l10n.more,
              visualDensity: VisualDensity.compact,
              onPressed: () =>
                  controller.isOpen ? controller.close() : controller.open(),
              icon: const ShellIcon(
                MdiIcons.dotsVertical,
                size: _actionIconSize,
              ),
            ),
          ),
        const SizedBox(width: 4),
      ],
    );
  }
}
