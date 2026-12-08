import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/provider/filtered_entry_list.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/native_app/model/native_state.serializable.dart';
import 'package:shell/overview/model/helm_card.dart';
import 'package:shell/overview/model/overview.dart';
import 'package:shell/overview/model/overview_content.dart';
import 'package:shell/overview/model/search_mode.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/ephemeral_window_state.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'overview_state.g.dart';

@Riverpod(keepAlive: true)
class OverviewState extends _$OverviewState {
  @override
  Overview build(ScreenId screenId) {
    return Overview(
      screenId: screenId,
      contentList: <OverviewContent>[].lock,
      isDisplayed: false,
    );
  }

  /// Toggle visibility of the overview
  void toggle() {
    final isDisplayed = !state.isDisplayed;
    state = state.copyWith(
      isDisplayed: isDisplayed,
      // A hidden overview shows no preview slot, so drop the stale selection.
      selectedIndex: isDisplayed ? state.selectedIndex : null,
      revealedCard: null,
    );
  }

  /// Shows the overview on the Helm.
  void showHelm() {
    state = state.copyWith(
      isDisplayed: true,
      selectedContentId: helmContentId,
      selectedIndex: null,
    );
  }

  /// Shows the overview on the Helm, with [card] in view.
  void showHelmCard(HelmCard card) {
    state = state.copyWith(
      isDisplayed: true,
      selectedContentId: helmContentId,
      selectedIndex: null,
      revealedCard: card,
    );
  }

  /// The Helm has brought the requested card into view.
  void cardRevealed() {
    state = state.copyWith(revealedCard: null);
  }

  /// Shows the overview focused on [windowId], bringing it into view.
  void show(EphemeralWindowId windowId) {
    final content = _windowContent(windowId);
    if (content == null) {
      return;
    }
    state = state.copyWith(
      isDisplayed: true,
      selectedContentId: content.contentId,
      selectedIndex: null,
    );
  }

  /// Hides the overview.
  void hide() {
    if (!state.isDisplayed) {
      return;
    }
    state = state.copyWith(
      isDisplayed: false,
      selectedIndex: null,
      revealedCard: null,
    );
  }

  /// Switches the search engine to [searchMode], clearing the selection (the
  /// new mode has a different result list).
  void setSearchMode(SearchMode searchMode) {
    if (state.searchMode == searchMode) {
      return;
    }
    state = state.copyWith(searchMode: searchMode, selectedIndex: null);
  }

  /// Selects the result at [index], or clears the selection when `null`.
  ///
  /// In Files mode a non-null [index] also opens the entry in a preview tab:
  /// the selected preview is reused (its entry replaced in place), an existing
  /// tab for the same path is selected, or a new tab is appended.
  void selectIndex(int? index) {
    final entry = _entryForIndex(index);
    if (entry == null) {
      if (state.selectedIndex == index) {
        return;
      }
      state = state.copyWith(selectedIndex: index);
      return;
    }

    final selected = state.selectedContent;
    if (selected is PreviewOverviewContent) {
      if (state.selectedIndex == index && selected.entry == entry) {
        return;
      }
      state = state.copyWith(
        contentList: state.contentList.replaceFirst(
          from: selected,
          to: selected.copyWith(entry: entry),
        ),
        selectedIndex: index,
      );
      return;
    }

    final existing = _previewContentFor(entry);
    if (existing != null) {
      state = state.copyWith(
        contentList: state.contentList.replaceFirst(
          from: existing,
          to: existing.copyWith(entry: entry),
        ),
        selectedContentId: existing.contentId,
        selectedIndex: index,
      );
      return;
    }

    final content = OverviewContent.preview(
      id: state.nextContentId,
      entry: entry,
    );
    state = state.copyWith(
      contentList: state.contentList.add(content),
      selectedContentId: content.contentId,
      nextContentId: state.nextContentId + 1,
      selectedIndex: index,
    );
  }

  /// The entry at [index] in the active Files list, or `null` when [index] is
  /// null or the list is not (yet) available.
  FileEntry? _entryForIndex(int? index) {
    if (index == null || state.searchMode != SearchMode.file) {
      return null;
    }
    // Only the results the overview is showing matter: unwatched, they are
    // rebuilt empty and yield no entry, which is the right answer.
    // ignore: riverpod_lint/only_use_keep_alive_inside_keep_alive
    final entryList = ref.read(filteredEntryListProvider(state.screenId)).value;
    if (entryList == null || index < 0 || index >= entryList.length) {
      return null;
    }
    return entryList[index];
  }

  /// The open preview tab showing [entry]'s path, if any.
  PreviewOverviewContent? _previewContentFor(FileEntry entry) {
    for (final content in state.contentList) {
      if (content is PreviewOverviewContent &&
          content.entry.path == entry.path) {
        return content;
      }
    }
    return null;
  }

  /// The window content for [windowId], if it is open.
  WindowOverviewContent? _windowContent(EphemeralWindowId windowId) {
    for (final content in state.contentList) {
      if (content is WindowOverviewContent && content.windowId == windowId) {
        return content;
      }
    }
    return null;
  }

  /// Displays the content named by [contentId] (the Helm id selects the Helm).
  void selectContent(String contentId) {
    if (state.selectedContentId == contentId && state.selectedIndex == null) {
      return;
    }
    state = state.copyWith(selectedContentId: contentId, selectedIndex: null);
  }

  /// Selects [windowId] as the overview's displayed window.
  void focusWindow(EphemeralWindowId windowId) {
    final content = _windowContent(windowId);
    if (content == null) {
      return;
    }
    selectContent(content.contentId);
  }

  /// Selects the Helm dashboard as the overview's displayed slot.
  void selectHelm() {
    selectContent(helmContentId);
  }

  /// Closes the content named by [contentId], selecting its neighbour (or the
  /// Helm when nothing is left).
  void closeContent(String contentId) {
    final index = state.contentList.indexWhere(
      (content) => content.contentId == contentId,
    );
    if (index < 0) {
      return;
    }
    final contentList = state.contentList.removeAt(index);
    final selectedContentId = state.selectedContentId == contentId
        ? (contentList.isEmpty
              ? helmContentId
              : contentList[index.clamp(0, contentList.length - 1)].contentId)
        : state.selectedContentId;
    state = state.copyWith(
      contentList: contentList,
      selectedContentId: selectedContentId,
    );
  }

  /// Start an new Ephemeral Application
  ///
  /// A native application has no process to run ephemerally: it opens as a
  /// tile of the screen's selected workspace instead, and the overview gets
  /// out of the way.
  void startEphemeralApplication(LocalizedDesktopEntry entry) {
    if (NativeApp.forAppId(entry.desktopEntry.id ?? '') != null) {
      _openNativeTile(entry);
      return;
    }
    final windowId = ref
        .read(windowManagerProvider.notifier)
        .createEphemeralWindowForDesktopEntry(entry, state.screenId);

    final content = OverviewContent.window(windowId);
    state = state.copyWith(
      contentList: state.contentList.add(content),
      selectedContentId: content.contentId,
      selectedIndex: null,
    );

    unawaited(ref.ephemeralWindowNotifier(windowId).launchSelf());
  }

  void _openNativeTile(LocalizedDesktopEntry entry) {
    final screen = ref.readScreen(state.screenId);
    if (screen.workspaceList.isEmpty) {
      return;
    }
    final workspaceId =
        screen.workspaceList[screen.selectedIndex.clamp(
          0,
          screen.workspaceList.length - 1,
        )];
    final windowId = ref
        .read(windowManagerProvider.notifier)
        .createPersistentWindowForDesktopEntry(entry);
    unawaited(
      ref
          .workspaceNotifier(workspaceId)
          .addWindow(windowId, selectWindow: true),
    );
    hide();
  }

  /// Opens [metaWindowId], a window no tile claims, in this overview as an
  /// ephemeral window, and selects it.
  ///
  /// The tile joins the overview before it is given the native window, so a
  /// window the user asked for (`navigationRequested`) is revealed here as
  /// soon as it is attached.
  Future<void> adoptMetaWindow(MetaWindowId metaWindowId) async {
    final windowId = await ref
        .read(windowManagerProvider.notifier)
        .createEphemeralWindowForMetaWindow(metaWindowId, state.screenId);
    final content = OverviewContent.window(windowId);
    state = state.copyWith(
      contentList: state.contentList.add(content),
      selectedContentId: content.contentId,
      selectedIndex: null,
    );
    ref.ephemeralWindowNotifier(windowId).addMetaWindow(metaWindowId);
  }

  void removeWindow(EphemeralWindowId windowId) {
    final content = _windowContent(windowId);
    if (content == null) {
      return;
    }
    closeContent(content.contentId);
  }
}
