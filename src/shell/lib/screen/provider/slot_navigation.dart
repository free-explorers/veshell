import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/focused_screen.dart';
import 'package:shell/screen/provider/monitor_for_screen.dart';
import 'package:shell/screen/provider/screen_slot.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'slot_navigation.g.dart';

@Riverpod(keepAlive: true)
SlotNavigation slotNavigation(Ref ref) => SlotNavigation(ref);

/// Moves through the workspaces of a slot: the ones of its main screen, then
/// of each screen merged with it, as a single list.
///
/// Any screen of the slot names it. A step starts from the screen in view,
/// whichever was given: a held tile can name the one it was over before.
class SlotNavigation {
  const SlotNavigation(this._ref);

  final Ref _ref;

  /// Brings [screenId] into view in its slot, on its selected workspace.
  ///
  /// The screen in view is the one that holds the keyboard: it follows when
  /// the slot has it.
  void activate(ScreenId screenId) {
    final slot = _ref.read(screenSlotProvider(screenId));
    final monitorId = _ref.read(monitorForScreenProvider(screenId));
    if (slot == null || monitorId == null || slot.activeId == screenId) {
      return;
    }
    final previous = slot.activeId;
    final focused = _ref.read(focusedScreenProvider);
    _ref
        .read(monitorConfigurationStateProvider(monitorId).notifier)
        .setActiveScreen(screenId);
    if (focused != null && slot.shows(focused)) {
      _ref.read(focusedScreenProvider.notifier).setFocusedScreen(screenId);
    }
    _ref.screenNotifier(previous).removeSelectedIfEmpty();
  }

  /// Selects [screenId]'s workspace at [index] and brings it into view.
  void select(ScreenId screenId, int index) {
    _ref.screenNotifier(screenId).selectWorkspace(index);
    activate(screenId);
  }

  /// Selects the workspace [delta] slots away (`-1` is the one above), in the
  /// next screen past the end of one; a no-op past either end of the list.
  void selectAdjacentWorkspace(ScreenId screenId, int delta) {
    final active = _ref.read(activeScreenIdProvider(screenId));
    final screen = _ref.readScreen(active);
    final index = screen.selectedIndex + delta;
    if (index >= 0 && index < screen.workspaceList.length) {
      _ref.screenNotifier(active).selectWorkspace(index);
      return;
    }
    final next = _neighbor(active, delta);
    if (next == null) return;
    select(
      next,
      delta > 0 ? 0 : _ref.readScreen(next).workspaceList.length - 1,
    );
  }

  /// Moves the selected tile to the workspace [delta] slots away, as
  /// [ScreenState.moveSelectedTileableToWorkspace].
  ///
  /// Alone in the first or last workspace of a screen, it crosses into the
  /// next one, in a workspace of its own on its near end.
  void moveSelectedTileableToWorkspace(ScreenId screenId, int delta) {
    final active = _ref.read(activeScreenIdProvider(screenId));
    final screen = _ref.readScreen(active);
    final source = _ref.readWorkspace(
      screen.workspaceList[screen.selectedIndex],
    );
    // The screen ends with its blank workspace.
    final isAtEnd = delta < 0
        ? screen.selectedIndex == 0
        : screen.selectedIndex >= screen.workspaceList.length - 2;
    final next = _neighbor(active, delta);
    if (next == null ||
        !isAtEnd ||
        source.applicationTiles.length != 1 ||
        // The application launcher is not a window.
        source.selectedIndex != 0) {
      _ref.screenNotifier(active).moveSelectedTileableToWorkspace(delta);
      return;
    }
    final target = _ref.screenNotifier(next);
    final int index;
    if (delta > 0) {
      index = 0;
      target.insertNewWorkspace(index);
    } else {
      index = _ref.readScreen(next).workspaceList.length - 1;
    }
    final targetWorkspaceId = _ref.readScreen(next).workspaceList[index];
    unawaited(
      _ref
          .read(workspaceStateProvider(targetWorkspaceId).notifier)
          .insertWindowAfterSelected(source.applicationTiles.single),
    );
    select(next, index);
  }

  /// The screen [delta] away from [screenId] in its slot.
  ScreenId? _neighbor(ScreenId screenId, int delta) {
    final screenIds = _ref.read(screenSlotProvider(screenId))?.shownScreenIds;
    if (screenIds == null) return null;
    final index = screenIds.indexOf(screenId) + delta;
    return index < 0 || index >= screenIds.length ? null : screenIds[index];
  }
}
