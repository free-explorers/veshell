import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:uuid/uuid.dart';

part 'screen_state.g.dart';

/// Screen provider
@riverpod
@JsonPersist()
class ScreenState extends _$ScreenState {
  String get persistKey => 'screen_$screenId';

  KeepAliveLink? _keepAliveLink;
  final _workspaceListenerMap =
      <WorkspaceId, ProviderSubscription<Workspace>>{};
  @override
  Screen build(ScreenId screenId) {
    _keepAliveLink = ref.keepAlive();
    final storage = ref.watch(persistentStorageStateProvider).requireValue;

    persist(
      key: persistKey,
      storage,
      options: const StorageOptions(cacheTime: StorageCacheTime.unsafe_forever),
    );

    state =
        stateOrNull ??
        Screen(
          screenId: screenId,
          workspaceList: const IListConst<WorkspaceId>([]),
          selectedIndex: 0,
        );
    // A screen always ends with the empty workspace that creates the next
    // one. A restore can violate that (the previous session ended with
    // windows in its last workspace), and so does a fresh screen's empty
    // list: normalize before the UI builds.
    if (_ensureNewWorkspaceSlot() case final before?) {
      final last = state.workspaceList.last;
      // No provider may change another while it builds.
      unawaited(
        Future.microtask(() {
          if (ref.mounted) _copyLaunchOptions(from: before, to: last);
        }),
      );
    }
    state = state.copyWith(
      selectedIndex: state.selectedIndex.clamp(
        0,
        state.workspaceList.length - 1,
      ),
    );

    // The empty tail workspace is a list invariant, not a one-off startup
    // fix. Keep the workspace listeners attached to whatever the list is now;
    // this also replaces subscriptions left over from a previous build.
    _syncWorkspaceListeners(state.workspaceList);
    // Whatever changed the list (a removal, a reorder, a workspace dragged
    // to another screen), it still ends with the blank workspace.
    listenSelf((prev, next) {
      if (next.workspaceList == prev?.workspaceList) return;
      _syncWorkspaceListeners(next.workspaceList);
      _addNewWorkspaceSlot();
    });

    return state;
  }

  /// Appends a blank workspace when the last one holds windows: the screen's
  /// "+", the only way to create a workspace on it, must always be there.
  ///
  /// Returns the workspace the one added follows, whose launch options it
  /// starts with; null when none was added, or when it is the first.
  WorkspaceId? _ensureNewWorkspaceSlot() {
    final last = state.workspaceList.lastOrNull;
    if (last != null && _isEmpty(last)) return null;
    createNewWorkspace();
    return last;
  }

  /// [_ensureNewWorkspaceSlot], once built.
  void _addNewWorkspaceSlot() {
    if (_ensureNewWorkspaceSlot() case final before?) {
      _copyLaunchOptions(from: before, to: state.workspaceList.last);
    }
  }

  void _copyLaunchOptions({
    required WorkspaceId from,
    required WorkspaceId to,
  }) => ref
      .read(workspaceStateProvider(to).notifier)
      .setLaunchOptions(ref.read(workspaceStateProvider(from)).launchOptions);

  bool _isEmpty(WorkspaceId workspaceId) =>
      ref.read(workspaceStateProvider(workspaceId)).applicationTiles.isEmpty;

  void _syncWorkspaceListeners(IList<WorkspaceId> workspaceList) {
    for (final element in _workspaceListenerMap.values) {
      element.close();
    }
    _workspaceListenerMap.clear();
    workspaceList.forEach(_listenToWorkspaceChanges);
  }

  Future<void> delete() async {
    _keepAliveLink?.close();
    for (final workspaceId in state.workspaceList) {
      await ref.read(workspaceStateProvider(workspaceId).notifier).delete();
    }
    await ref
        .read(persistentStorageStateProvider)
        .requireValue
        .delete(persistKey);
    ref.invalidate(overviewStateProvider(screenId));
    ref.invalidateSelf();
  }

  /// Listen to workspace changes in order to always have a blank workspace
  /// at the end of the list
  void _listenToWorkspaceChanges(WorkspaceId workspaceId) {
    if (_workspaceListenerMap.containsKey(workspaceId)) {
      return;
    }
    final workspaceListener = ref.listen(workspaceStateProvider(workspaceId), (
      previous,
      workspace,
    ) {
      final isLast = state.workspaceList.last == workspaceId;
      final isBeforeLast =
          state.workspaceList.length > 1 &&
          state.workspaceList[state.workspaceList.length - 2] == workspaceId;

      // The blank last workspace got a window: a new blank one follows.
      if (isLast) _addNewWorkspaceSlot();

      // The blank one was there before these options were chosen: it follows
      // them, unless its own were.
      if (isBeforeLast &&
          previous != null &&
          previous.launchOptions != workspace.launchOptions) {
        final last = state.workspaceList.last;
        if (ref.read(workspaceStateProvider(last)).launchOptions ==
            previous.launchOptions) {
          _copyLaunchOptions(from: workspaceId, to: last);
        }
      }

      // if the before last workspace become empty
      // and the last empty workspace is not focused
      // remove the last empty workspace
      if (isBeforeLast &&
          workspace.applicationTiles.isEmpty &&
          state.selectedIndex != state.workspaceList.length - 1) {
        // Just delay the remove call to ensure that
        // a window is not being transfered
        final workspaceIdToCheck = state.workspaceList.last;
        unawaited(
          Future.delayed(Duration.zero, () {
            // Re-checked: in between, the workspace may have got a window
            // back (it must not become the last one with it), or the blank
            // been selected.
            if (state.workspaceList.last == workspaceIdToCheck &&
                state.selectedIndex != state.workspaceList.length - 1 &&
                _isEmpty(workspaceIdToCheck) &&
                _isEmpty(workspaceId)) {
              removeWorkspace(workspaceIdToCheck);
              unawaited(
                ref
                    .read(workspaceStateProvider(workspaceIdToCheck).notifier)
                    .delete(),
              );
            }
          }),
        );
      }
    });
    _workspaceListenerMap[workspaceId] = workspaceListener;
  }

  void insertWorkspace(WorkspaceId workspaceId, int index) {
    final newSelectedIndex = state.selectedIndex >= index
        ? state.selectedIndex + 1
        : state.selectedIndex;
    state = state.copyWith(
      workspaceList: state.workspaceList.insert(index, workspaceId),
      selectedIndex: newSelectedIndex,
    );
  }

  void removeWorkspace(WorkspaceId workspaceId) {
    if (!state.workspaceList.contains(workspaceId)) return;
    final removedIndex = state.workspaceList.indexOf(workspaceId);
    final workspaceList = state.workspaceList.remove(workspaceId);
    final newSelectedIndex = state.selectedIndex > removedIndex
        ? state.selectedIndex - 1
        : state.selectedIndex;
    state = state.copyWith(
      workspaceList: workspaceList,
      // The last workspace removed while selected: its predecessor is.
      selectedIndex: workspaceList.isEmpty
          ? 0
          : newSelectedIndex.clamp(0, workspaceList.length - 1),
    );
  }

  /// Moves [workspaceId] to the end of [target]'s list, before the blank
  /// workspace it ends with. Neither screen selects it.
  void moveWorkspaceToScreen(WorkspaceId workspaceId, ScreenId target) {
    if (target == screenId || !state.workspaceList.contains(workspaceId)) {
      return;
    }
    final index =
        ref.read(screenStateProvider(target)).workspaceList.length - 1;
    removeWorkspace(workspaceId);
    ref
        .read(screenStateProvider(target).notifier)
        .insertWorkspace(workspaceId, index);
  }

  void updateWorkspaceList(IList<WorkspaceId> workspaceList) {
    final newSelectedIndex = workspaceList.indexOf(
      state.workspaceList[state.selectedIndex],
    );
    state = state.copyWith(
      workspaceList: workspaceList,
      selectedIndex: newSelectedIndex,
    );
  }

  WorkspaceId createNewWorkspace() {
    final workspaceId = const Uuid().v4();
    state = state.copyWith(workspaceList: state.workspaceList.add(workspaceId));
    return workspaceId;
  }

  void selectWorkspace(int index) {
    if (index == state.selectedIndex) {
      return;
    }
    var newIndex = index;
    final previousIndex = state.selectedIndex;
    final previousWorkspaceId = state.workspaceList[previousIndex];
    final previousWorkspaceState = ref.read(
      workspaceStateProvider(previousWorkspaceId),
    );
    if (previousWorkspaceId != state.workspaceList.last &&
        previousWorkspaceState.applicationTiles.isEmpty &&
        state.workspaceList.length > 1) {
      state = state.copyWith(
        workspaceList: state.workspaceList.remove(previousWorkspaceId),
      );
      if (index > previousIndex) {
        newIndex--;
      }
    }
    state = state.copyWith(selectedIndex: newIndex);
  }

  /// Removes the selected workspace when it is empty and not the last one, as
  /// [selectWorkspace] does when it leaves it: another screen merged with this
  /// one comes into view.
  void removeSelectedIfEmpty() {
    final selected = state.workspaceList[state.selectedIndex];
    if (selected != state.workspaceList.last && _isEmpty(selected)) {
      removeWorkspace(selected);
    }
  }

  /// Inserts an empty workspace at [index], for a tile about to move into it.
  void insertNewWorkspace(int index) {
    final workspaceId = const Uuid().v4();
    insertWorkspace(workspaceId, index);
  }

  /// Selects the workspace [delta] slots away (`-1` is the one above); a step
  /// past either end of the list is a no-op.
  void selectAdjacentWorkspace(int delta) {
    final index = state.selectedIndex + delta;
    if (index < 0 || index >= state.workspaceList.length) return;
    selectWorkspace(index);
  }

  /// Moves the workspace at [oldIndex] to [newIndex].
  ///
  /// The moved workspace stays selected.
  void reorderWorkspace(int oldIndex, int newIndex) {
    final workspaceList = state.workspaceList;
    final workspaceId = workspaceList[oldIndex];
    state = state.copyWith(
      workspaceList: workspaceList
          .removeAt(oldIndex)
          .insert(newIndex, workspaceId),
      selectedIndex: newIndex,
    );
  }

  /// Moves the selected workspace one slot towards the start of the list.
  ///
  /// The last workspace is the always-present empty slot used to create a new
  /// workspace; it is pinned last and is never reordered.
  void moveSelectedWorkspaceAbove() {
    final index = state.selectedIndex;
    if (index <= 0 || index >= state.workspaceList.length - 1) return;
    reorderWorkspace(index, index - 1);
  }

  /// Moves the selected workspace one slot towards the end of the list,
  /// stopping before the pinned empty "new workspace" slot.
  void moveSelectedWorkspaceBelow() {
    final index = state.selectedIndex;
    if (index < 0 || index >= state.workspaceList.length - 2) return;
    reorderWorkspace(index, index + 1);
  }

  /// Moves the selected workspace's selected tileable to the workspace [delta]
  /// slots away (`-1` is the workspace above, `+1` the one below).
  ///
  /// The tile lands right after the destination's selected tile and is
  /// selected there (see `WorkspaceState.insertWindowAfterSelected`), and the
  /// screen navigates to the destination so the tile is followed as it moves.
  /// The application launcher slot is not a window and is left alone. Above
  /// the first workspace, a new one is made for the tile, unless it is alone
  /// in its own; past the last, the move is a no-op. The destination's
  /// `insertWindow` owns the transfer, including removal from the source.
  void moveSelectedTileableToWorkspace(int delta) {
    var targetIndex = state.selectedIndex + delta;
    if (targetIndex >= state.workspaceList.length) {
      return;
    }
    final sourceWorkspaceId = state.workspaceList[state.selectedIndex];
    final source = ref.read(workspaceStateProvider(sourceWorkspaceId));
    final selectedIndex = source.selectedIndex;
    // The slot at `applicationTiles.length` is the application launcher, not
    // a reorderable window.
    if (selectedIndex < 0 || selectedIndex >= source.applicationTiles.length) {
      return;
    }
    if (targetIndex < 0) {
      if (source.applicationTiles.length == 1) return;
      targetIndex = 0;
      final newWorkspaceId = const Uuid().v4();
      insertWorkspace(newWorkspaceId, targetIndex);
      _copyLaunchOptions(from: sourceWorkspaceId, to: newWorkspaceId);
    }
    final targetWorkspaceId = state.workspaceList[targetIndex];
    final windowId = source.applicationTiles[selectedIndex];
    unawaited(
      ref
          .read(workspaceStateProvider(targetWorkspaceId).notifier)
          .insertWindowAfterSelected(windowId),
    );
    // Follow the tile: navigate to the workspace it moved to.
    selectWorkspace(targetIndex);
  }

  void setCustomLabel(String? label) {
    state = state.copyWith(label: label);
  }

  void toggleZenMode() {
    state = state.copyWith(zenMode: !state.zenMode);
  }

  void toggleStatusBar() {
    state = state.copyWith(showStatusBar: !state.showStatusBar);
  }
}

/// Access to [ScreenState] for keepAlive providers.
///
/// riverpod_lint flags keepAlive providers that use auto-dispose ones, but it
/// cannot see a `ref.keepAlive()` link taken by hand. The state pins itself with one from `build` until `delete`, so using
/// it from a keepAlive provider is safe.
/// Only add accessors here for that reason: route anything else through
/// `ref` so the lint keeps checking it.
extension ScreenStateAccess on Ref {
  Screen readScreen(ScreenId id) => read(screenStateProvider(id));

  Screen watchScreen(ScreenId id) => watch(screenStateProvider(id));

  ScreenState screenNotifier(ScreenId id) =>
      read(screenStateProvider(id).notifier);
}
