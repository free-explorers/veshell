// Enum values spell freedesktop menu categories exactly (Game, AudioVideo...).
// ignore_for_file: constant_identifier_names

import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';

part 'workspace_state.g.dart';

/// Typedef for WindowId
typedef WorkspaceId = String;

/// Desktop categories
enum WorkspaceCategory {
  Game,
  Development,
  Video,
  Audio,
  AudioVideo,
  Graphics,
  Office,
  Science,
  Education,
  FileManager,
  InstantMessaging,
  Network,
  Settings,
  System,
  Utility,
}

enum MeaningfulApplicationCategory { IDE, WebBrowser, Player }

extension WorkspaceCategoryLocalization on WorkspaceCategory {
  String localizedName(AppLocalizations l10n) => switch (this) {
    WorkspaceCategory.Game => l10n.game,
    WorkspaceCategory.Development => l10n.development,
    WorkspaceCategory.Video => l10n.video,
    WorkspaceCategory.Audio => l10n.audio,
    WorkspaceCategory.AudioVideo => l10n.audioVideo,
    WorkspaceCategory.Graphics => l10n.graphics,
    WorkspaceCategory.Office => l10n.office,
    WorkspaceCategory.Science => l10n.science,
    WorkspaceCategory.Education => l10n.education,
    WorkspaceCategory.FileManager => l10n.fileManager,
    WorkspaceCategory.InstantMessaging => l10n.instantMessaging,
    WorkspaceCategory.Network => l10n.network,
    WorkspaceCategory.Settings => l10n.settings,
    WorkspaceCategory.System => l10n.system,
    WorkspaceCategory.Utility => l10n.utility,
  };
}

/// Workspace provider
@riverpod
@JsonPersist()
class WorkspaceState extends _$WorkspaceState {
  KeepAliveLink? _keepAliveLink;

  /// The window selected before the current one, selected again when the
  /// current one leaves the workspace; `null` when there is none to go back
  /// to. In memory only.
  ApplicationTileId? _previousSelectedWindow;

  /// The selected window, `null` when the application launcher is selected.
  ApplicationTileId? get _selectedWindow =>
      state.applicationTiles.elementAtOrNull(state.selectedIndex);

  String get persistKey => 'workspace_$workspaceId';
  @override
  Workspace build(WorkspaceId workspaceId) {
    _keepAliveLink = ref.keepAlive();
    persist(
      key: persistKey,
      ref.watch(persistentStorageStateProvider).requireValue,
      options: const StorageOptions(cacheTime: StorageCacheTime.unsafe_forever),
    );

    return stateOrNull?.copyWith(
          applicationTiles: stateOrNull!.applicationTiles.where((tileableId) {
            try {
              ref.read(applicationTileStateProvider(tileableId));
              return true;
            } catch (e) {
              print(
                'Failed to load applicationTilesState while restoring workspace state',
              );
              return false;
            }
          }).toIList(),
        ) ??
        Workspace(
          workspaceId: workspaceId,
          applicationTiles: <ApplicationTileId>[].lock,
          selectedIndex: 0,
          visibleLength: 1,
        );
  }

  Future<void> delete() async {
    final storage = ref.read(persistentStorageStateProvider).requireValue;
    ref.onDispose(() {
      storage.delete(persistKey);
    });
    for (final windowId in state.applicationTiles) {
      ref
          .read(applicationTileStateProvider(windowId).notifier)
          .closeWindow(forceRemove: true);
    }
    _keepAliveLink?.close();
  }

  void reorderWindowList(IList<ApplicationTileId> newWindowList) {
    // first check if the list contain the same elements
    // then check if the elements are in different order
    if (!state.applicationTiles.equalItems(newWindowList) &&
        state.applicationTiles.length == newWindowList.length &&
        state.applicationTiles.every(
          (element) => newWindowList.contains(element),
        )) {
      state = state.copyWith(
        applicationTiles: newWindowList,
        selectedIndex: newWindowList.indexOf(
          state.applicationTiles[state.selectedIndex],
        ),
      );
    }
  }

  /// Moves the selected window one slot to the left.
  ///
  /// Does nothing when the application launcher is selected, since the
  /// launcher is not a window and cannot be reordered.
  void moveSelectedWindowLeft() => _moveSelectedWindow(-1);

  /// Moves the selected window one slot to the right.
  ///
  /// Does nothing when the application launcher is selected, since the
  /// launcher is not a window and cannot be reordered.
  void moveSelectedWindowRight() => _moveSelectedWindow(1);

  void _moveSelectedWindow(int direction) {
    final index = state.selectedIndex;
    // The application launcher is the extra slot right after the windows, so
    // an index at (or past) the window count is not a reorderable window.
    if (index < 0 || index >= state.applicationTiles.length) return;
    final target = index + direction;
    if (target < 0 || target >= state.applicationTiles.length) return;
    final windowList = state.applicationTiles;
    state = state.copyWith(
      applicationTiles: windowList
          .removeAt(index)
          .insert(target, windowList[index]),
      selectedIndex: target,
    );
  }

  Future<void> addWindow(
    ApplicationTileId windowId, {
    bool selectWindow = false,
  }) async {
    return insertWindow(
      windowId,
      state.applicationTiles.length,
      selectWindow: selectWindow,
    );
  }

  /// Inserts [windowId] right after the selected tile (at the end when the
  /// application launcher is selected) and selects it.
  Future<void> insertWindowAfterSelected(ApplicationTileId windowId) {
    final length = state.applicationTiles.length;
    final index = state.selectedIndex < length
        ? state.selectedIndex + 1
        : length;
    return insertWindow(windowId, index, selectWindow: true);
  }

  Future<void> insertWindow(
    ApplicationTileId windowId,
    int index, {
    bool selectWindow = false,
  }) async {
    // Moving a window onto its own workspace is a no-op, not remove/reinsert.
    // In particular, the append index was computed before removal and would
    // be past the end of the shortened list.
    if (state.applicationTiles.contains(windowId)) {
      if (selectWindow) this.selectWindow(windowId);
      return;
    }
    final windowWorkspaceMap = ref.read(windowWorkspaceMapProvider);
    if (windowWorkspaceMap.containsKey(windowId)) {
      await ref
          .read(workspaceStateProvider(windowWorkspaceMap[windowId]!).notifier)
          .removeWindow(windowId);
    }
    final newWindowList = state.applicationTiles.insert(index, windowId);
    if (selectWindow) _previousSelectedWindow = _selectedWindow;
    // An empty workspace takes no fixed icon: one saved on it before that
    // rule does not come back with its first window.
    final forcedCategory = state.applicationTiles.isEmpty
        ? null
        : state.forcedCategory;
    state = state.copyWith(
      applicationTiles: newWindowList,
      forcedCategory: forcedCategory,
      category: forcedCategory ?? await _determineCategory(newWindowList),
      selectedIndex: selectWindow ? index : state.selectedIndex,
    );
    ref
        .read(windowWorkspaceMapProvider.notifier)
        .set(windowId, state.workspaceId);
  }

  Future<void> removeWindow(ApplicationTileId windowId) async {
    final removedIsCurrentlyFocused =
        state.selectedIndex < state.applicationTiles.length &&
        windowId == state.applicationTiles[state.selectedIndex];
    final removedIndex = state.applicationTiles.indexOf(windowId);
    final newWindowList = state.applicationTiles.remove(windowId);

    // A tile removed before the leading one shown pulls the shown tiles back
    // one slot: the view follows them, so what is on screen stays put.
    final firstVisibleIndex =
        removedIndex >= 0 && removedIndex < state.firstVisibleIndex
        ? state.firstVisibleIndex - 1
        : state.firstVisibleIndex;

    var selectedIndex = state.selectedIndex;
    final previous = _previousSelectedWindow;
    if (removedIsCurrentlyFocused) {
      // Back to the window selected before, if it is still here.
      if (previous != null && newWindowList.contains(previous)) {
        selectedIndex = newWindowList.indexOf(previous);
      }
      _previousSelectedWindow = null;
    } else {
      if (previous == windowId) _previousSelectedWindow = null;
      if (selectedIndex < state.applicationTiles.length) {
        selectedIndex = newWindowList.indexOf(
          state.applicationTiles[state.selectedIndex],
        );
      } else {
        selectedIndex--;
      }
    }
    // A fixed icon belongs to the windows it was chosen for.
    final forcedCategory = newWindowList.isEmpty ? null : state.forcedCategory;
    state = state.copyWith(
      applicationTiles: newWindowList,
      forcedCategory: forcedCategory,
      category: forcedCategory ?? await _determineCategory(newWindowList),
      selectedIndex: selectedIndex,
      firstVisibleIndex: firstVisibleIndex,
    );

    final workspaceId = ref.read(windowWorkspaceMapProvider).get(windowId);
    if (workspaceId != null && workspaceId == state.workspaceId) {
      ref.read(windowWorkspaceMapProvider.notifier).remove(windowId);
    }
  }

  /// Fixes the workspace's category, shown as its icon whatever the windows
  /// it holds; `null` goes back to the category detected from its windows.
  ///
  /// An empty workspace takes no fixed icon: it is a screen's "+", or gone
  /// once left; it loses its icon when emptied (see [removeWindow]).
  Future<void> setForcedCategory(WorkspaceCategory? category) async {
    if (category != null && state.applicationTiles.isEmpty) return;
    state = state.copyWith(forcedCategory: category);
    final resolved =
        category ?? await _determineCategory(state.applicationTiles);
    // The windows may have changed, or the choice been made again, while the
    // desktop entries were read; only the latest choice applies.
    if (state.forcedCategory != category) return;
    state = state.copyWith(category: resolved);
  }

  void selectWindow(ApplicationTileId windowId) {
    final index = state.applicationTiles.indexOf(windowId);
    if (index == -1) return;
    if (index == state.selectedIndex) return;
    _previousSelectedWindow = _selectedWindow;
    state = state.copyWith(selectedIndex: index);
  }

  void setSelectedIndex(int index) {
    if (index != state.selectedIndex) {
      _previousSelectedWindow = _selectedWindow;
    }
    state = state.copyWith(selectedIndex: index);
  }

  /// Selects the tileable [delta] slots away (`-1` is the one on the left).
  ///
  /// The application launcher is the slot right after the windows, so it can
  /// be selected too; a step past either end is a no-op.
  void selectAdjacentTileable(int delta) {
    final index = state.selectedIndex + delta;
    if (index < 0 || index > state.applicationTiles.length) return;
    setSelectedIndex(index);
  }

  /// Records the leading (leftmost/topmost) tile currently shown by the
  /// workspace's sliding container.
  ///
  /// The container is rebuilt from scratch when its workspace scrolls off the
  /// screen's page view, which drops its scroll offset. Persisting the leading
  /// index lets the container restore the exact window it was showing instead
  /// of anchoring the selected tile at the leading edge on every remount.
  void setFirstVisibleIndex(int index) {
    if (index == state.firstVisibleIndex) return;
    state = state.copyWith(firstVisibleIndex: index);
  }

  void setVisibleLength(int length) {
    state = state.copyWith(visibleLength: length);
  }

  /// Shows [delta] more tiles side by side (fewer when negative), never
  /// fewer than one.
  void changeVisibleLength(int delta) {
    setVisibleLength(math.max(1, state.visibleLength + delta));
  }

  Future<WorkspaceCategory?> _determineCategory(
    IList<ApplicationTileId> applicationTiles,
  ) async {
    final appIdList = applicationTiles
        .map(
          (windowId) => ref.read(
            applicationTileStateProvider(
              windowId,
            ).select((value) => value.properties.appId),
          ),
        )
        .nonNulls
        .toList();
    if (appIdList.isEmpty) return null;
    final categoryScoreMap = <WorkspaceCategory, int>{};

    for (final app in appIdList) {
      final workspaceCategoryCandidateList = <WorkspaceCategory>[];
      var multiplier = 1;
      final entry = await ref.read(
        localizedDesktopEntryForIdProvider(app).future,
      );
      if (entry != null) {
        final categoriesString =
            entry.entries[DesktopEntryKey.categories.string];
        final appCategoryList = categoriesString != null
            ? categoriesString.split(';')
            : <String>[];
        for (final appCategory in appCategoryList) {
          final workspaceCategory = WorkspaceCategory.values.firstWhereOrNull(
            (workspaceCategory) => workspaceCategory.name == appCategory,
          );
          if (workspaceCategory != null) {
            workspaceCategoryCandidateList.add(workspaceCategory);
          }
          final meaningfulCategory = MeaningfulApplicationCategory.values
              .firstWhereOrNull(
                (meaningfulCategory) => meaningfulCategory.name == appCategory,
              );
          if (meaningfulCategory != null) {
            multiplier += 1;
          }
        }

        for (final workspaceCategoryCandidate
            in workspaceCategoryCandidateList) {
          if (categoryScoreMap.containsKey(workspaceCategoryCandidate)) {
            categoryScoreMap[workspaceCategoryCandidate] =
                categoryScoreMap[workspaceCategoryCandidate]! + 1 * multiplier;
          } else {
            categoryScoreMap[workspaceCategoryCandidate] = 1 * multiplier;
          }
        }
      }
    }
    MapEntry<WorkspaceCategory, int>? mostRatedCategoryEntry;
    for (final entry in categoryScoreMap.entries) {
      if (mostRatedCategoryEntry == null ||
          entry.value > mostRatedCategoryEntry.value) {
        mostRatedCategoryEntry = entry;
        mostRatedCategoryEntry = entry;
      }

      if (entry.value == mostRatedCategoryEntry.value &&
          WorkspaceCategory.values.indexOf(entry.key) <
              WorkspaceCategory.values.indexOf(mostRatedCategoryEntry.key)) {
        mostRatedCategoryEntry = entry;
      }
    }
    return mostRatedCategoryEntry?.key;
  }
}

/// Access to [WorkspaceState] for keepAlive providers.
///
/// riverpod_lint flags keepAlive providers that use auto-dispose ones, but it
/// cannot see a `ref.keepAlive()` link taken by hand. The state pins itself with one from `build` until `delete`, so using
/// it from a keepAlive provider is safe.
/// Only add accessors here for that reason: route anything else through
/// `ref` so the lint keeps checking it.
extension WorkspaceStateAccess on Ref {
  Workspace readWorkspace(WorkspaceId id) => read(workspaceStateProvider(id));

  Workspace watchWorkspace(WorkspaceId id) => watch(workspaceStateProvider(id));

  WorkspaceState workspaceNotifier(WorkspaceId id) =>
      read(workspaceStateProvider(id).notifier);
}
