import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/files_places.dart';
import 'package:shell/file_preview/widget/media_preview.dart';
import 'package:shell/files_app/model/files_layout.dart';
import 'package:shell/files_app/model/files_navigation.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/files_app/provider/files_controller.dart';
import 'package:shell/files_app/provider/files_listing.dart';
import 'package:shell/files_app/provider/files_tasks.dart';
import 'package:shell/files_app/widget/files_columns.dart';
import 'package:shell/files_app/widget/files_menu.dart';
import 'package:shell/files_app/widget/files_panes.dart';
import 'package:shell/files_app/widget/files_preview_pane.dart';
import 'package:shell/files_app/widget/files_rename_field.dart';
import 'package:shell/files_app/widget/files_split.dart';
import 'package:shell/files_app/widget/files_task_bar.dart';
import 'package:shell/files_app/widget/files_toolbar.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The Files application in an open tile.
///
/// Everything it shows comes from the tile's [state] (folder, selection,
/// scroll position) and every move writes it back through the tile,
/// so the layout can change with the tile's width, and the tile can close and
/// reopen, without losing the position. What it does is its
/// [FilesController]'s; it lays out what that shows.
class FilesApp extends HookConsumerWidget {
  const FilesApp({
    required this.windowId,
    required this.state,
    required this.focusNode,
    super.key,
  });

  final ApplicationTileId windowId;
  final FilesNativeState state;

  /// The tile's primary focus node: the keyboard always acts on the current
  /// folder's list.
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final files = useMemoized(
      () => FilesController(
        container: ProviderScope.containerOf(context, listen: false),
        windowId: windowId,
        focusNode: focusNode,
      ),
      [windowId, focusNode],
    );
    // Declared before it is listened to: hooks are disposed last first.
    useEffect(() => files.dispose, [files]);
    useListenable(files);

    final current = DirectoryPath(state.path);
    final entries = sortedEntriesOf(ref, current);
    // The folders whose parent is the Places level.
    final rootPlaces = ref.watch(filesRootsProvider);
    final roots = {for (final root in rootPlaces) root.path};
    files.sync(
      state: state,
      entries: entries.value,
      roots: roots,
      untitledFolder: context.l10n.untitledFolder,
    );
    final selected = files.selected;

    // A folder entered from the keyboard selects its first entry once
    // listed, so the keyboard goes on from there; one clicked selects
    // nothing (the click's target is the folder).
    useEffect(() {
      files.selectFirstWhenListed();
      return null;
    }, [entries.value, state.path]);

    // Each folder is made ready as it is shown: the places read again, a
    // volume mounted, a trash given its folder.
    useEffect(() {
      files.prepare(state.path);
      return null;
    }, [state.path]);

    // Touch gets larger targets; a mouse or a touchpad keeps the list dense.
    final isTouch = useState(false);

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

    final canUndo = ref.watch(
      filesTasksProvider(windowId).select((tasks) => tasks.undo != null),
    );
    final inTrash = files.inTrash;
    final trashed = files.trashed;
    final inPlaces = files.inPlaces;

    final menu = useMemoized(MenuController.new);
    final menuArea = useMemoized(GlobalKey.new);
    // The entry the context menu is for; null for the folder itself.
    final menuEntry = useState<FileEntry?>(null);
    // The parent folder when the menu is for an entry of the parent column:
    // its actions are for that entry, where it is.
    final menuFolder = useState<String?>(null);

    void openMenuAt(Offset globalPosition) {
      final box = menuArea.currentContext?.findRenderObject();
      if (box is RenderBox) {
        menu.open(position: box.globalToLocal(globalPosition));
      }
    }

    void openMenu(FileEntry? entry, Offset globalPosition) {
      if (inPlaces) {
        return;
      }
      menuFolder.value = null;
      if (entry != null && !files.selection().contains(entry.path.path)) {
        final path = entry.path.path;
        files
          ..unmark(path)
          ..update((s) => s.select(path));
      }
      menuEntry.value = entry;
      openMenuAt(globalPosition);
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
      openMenuAt(globalPosition);
    }

    void resizePreview(double fraction) =>
        files.update((s) => s.copyWith(previewFraction: fraction));
    void resetPreviewSize() =>
        files.update((s) => s.copyWith(previewFraction: null));
    void goTo(FileEntry entry) => files.update((s) => s.goTo(entry.path.path));

    final rowExtent = isTouch.value
        ? filesTouchRowExtent
        : filesPointerRowExtent;
    final animate = !MediaQuery.disableAnimationsOf(context);
    final renamingInList = files.renamingInList;

    return MediaPlaybackScope(
      keys: files.playbackKeys,
      child: Focus(
        focusNode: focusNode,
        onKeyEvent: files.onKey,
        child: Listener(
          onPointerDown: (event) {
            isTouch.value = event.kind == PointerDeviceKind.touch;
            // A press in the name being edited places the cursor there.
            if (FilesRenameField.pressedInside(event)) {
              return;
            }
            files.pressEndedRename = files.renaming != null;
            focusNode.requestFocus();
          },
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerLowest,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (files.selectionMode)
                  FilesSelectionBar(
                    count: files.marked.length,
                    onClose: files.leaveSelectionMode,
                    onSelectAll: files.selectAll,
                    onCut: trashed ? null : () => files.copy(cut: true),
                    onCopy: () => files.copy(cut: false),
                    onRestore: inTrash ? files.restore : null,
                    inTrash: inTrash,
                    onRename: files.marked.length == 1 && !trashed
                        ? files.startRename
                        : null,
                    onTrash: files.trash,
                  )
                else
                  FilesToolbar(
                    state: state,
                    onNavigate: files.update,
                    roots: roots,
                    onEmptyTrash:
                        inTrash && (entries.value?.isNotEmpty ?? false)
                        ? files.emptyTrash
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
                          final currentColumn = FilesEntryColumn(
                            key: ValueKey(('current', state.path)),
                            path: state.path,
                            entries: entries,
                            highlightedPath: state.selectedPath,
                            markedPaths: files.marked,
                            leavingPaths: files.leaving,
                            renamingPath: renamingInList,
                            onRenameDone: files.finishRename,
                            onSecondaryTap: openMenu,
                            selectionMode: files.selectionMode,
                            dragDataFor: trashed || inPlaces
                                ? null
                                : (entry) =>
                                      files.dragDataFor(entry, state.path),
                            onLongPress: inPlaces
                                ? null
                                : files.enterSelectionMode,
                            onDrop: trashed || inPlaces ? null : files.dropInto,
                            onSpringLoad: goTo,
                            rowExtent: rowExtent,
                            initialScrollOffset: state.scrollOffset,
                            onScrolled: (offset) =>
                                files.update((s) => s.scrolledTo(offset)),
                            onTap: (entry) => files.tapCurrent(entry, layout),
                          );
                          final preview = FilesPreviewPane(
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
                            selectionCount: files.marked.length,
                            // The folder shown itself has none: it is acted
                            // on from where it is listed.
                            actions: selected == null
                                ? const []
                                : filesEntryActions(context, files, selected),
                            onRename: selected == null
                                ? null
                                : files.renameInHeader(selected),
                            renaming:
                                files.renamingInHeader &&
                                selected != null &&
                                files.renaming == selected.path.path,
                            onRenameDone: (name) {
                              if (files.renaming case final path?) {
                                files.finishRename(path, name);
                              }
                            },
                            onOpen: files.openEntry,
                            onDrop: files.dropInto,
                            onNavigate: (path, {select}) => files.update(
                              (s) => s.goTo(path, select: select),
                            ),
                            onClose: layout == FilesLayout.narrow
                                ? () => files.previewOpen = false
                                : null,
                          );
                          return switch (layout) {
                            FilesLayout.narrow => Stack(
                              fit: StackFit.expand,
                              children: [
                                FilesSlidingPanes(
                                  path: state.path,
                                  direction: direction,
                                  animate: animate,
                                  child: currentColumn,
                                ),
                                FilesPreviewSheet(
                                  open:
                                      files.previewOpen &&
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
                              start: FilesSlidingPanes(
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
                              start: FilesSlidingPanes(
                                path: state.path,
                                direction: direction,
                                animate: animate,
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      flex: 2,
                                      child: FilesParentColumn(
                                        path: state.path,
                                        roots: roots,
                                        rowExtent: rowExtent,
                                        onTap: files.tapParent,
                                        onSecondaryTap: openParentMenu,
                                        renamingPath: renamingInList,
                                        onRenameDone: files.finishRename,
                                        leavingPaths: files.leaving,
                                        dragDataFor: files.dragDataFor,
                                        onDrop: files.dropInto,
                                        onSpringLoad: goTo,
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
                            if (files.renaming == null) {
                              focusNode.requestFocus();
                            }
                          },
                          menuChildren: filesMenuItems(
                            context,
                            files,
                            entry: menuEntry.value,
                            parentFolder: menuFolder.value,
                            canUndo: canUndo,
                          ),
                          child: const SizedBox.shrink(),
                        ),
                      ),
                    ],
                  ),
                ),
                FilesTaskBar(
                  windowId: windowId,
                  onUndo: canUndo ? () => unawaited(files.undo()) : null,
                  onPaste: trashed || inPlaces
                      ? null
                      : () => unawaited(files.paste()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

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
