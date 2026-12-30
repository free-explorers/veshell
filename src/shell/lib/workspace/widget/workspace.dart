import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/provider/focused_screen.dart';
import 'package:shell/screen/provider/pointer_screen.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/screen/util/keyboard_hold.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/screen/widget/focus_follows_mouse.dart';
import 'package:shell/screen/widget/zen_collapse.dart';
import 'package:shell/settings/provider/state/focus_indicator_setting.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/shared/widget/saturation_filter.dart';
import 'package:shell/shared/widget/sliding_container.dart';
import 'package:shell/shortcut_manager/model/layout_intents.dart';
import 'package:shell/shortcut_manager/model/navigation_intents.dart';
import 'package:shell/theme/provider/theme.dart';
import 'package:shell/tile_grab/model/tile_drop.dart';
import 'package:shell/tile_grab/model/tile_grab_marker.dart';
import 'package:shell/tile_grab/provider/tile_grab_controller.dart';
import 'package:shell/tile_grab/widget/tile_drop_slot.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/starting_tiles.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/launch_morphs.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/current_workspace_id.dart';
import 'package:shell/workspace/widget/launch_morph_layer.dart';
import 'package:shell/workspace/widget/tile_removal_ghost.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/application_launcher.dart';
import 'package:shell/workspace/widget/tileable/application_tile/application_tile.dart';
import 'package:shell/workspace/widget/tileable/tileable.dart';
import 'package:shell/workspace/widget/workspace_focusable.dart';
import 'package:shell/workspace/widget/workspace_panel.dart';

class WorkspaceWidget extends HookConsumerWidget {
  const WorkspaceWidget({
    required this.workspaceId,
    required this.isSelected,
    super.key,
  });

  final bool isSelected;
  final String workspaceId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final windowManager = ref.watch(windowManagerProvider.notifier);
    final workspaceState = ref.watch(workspaceStateProvider(workspaceId));
    final zenMode = ref.watch(
      screenStateProvider(
        CurrentScreenId.of(context),
      ).select((screen) => screen.zenMode),
    );
    final overviewDisplayed = ref.watch(
      overviewStateProvider(
        CurrentScreenId.of(context),
      ).select((state) => state.isDisplayed),
    );

    // The workspace as of the previous build, and the faces of the tiles its
    // last change removed, by the slot they are drawn under.
    final previousState = useRef<Workspace?>(null);
    final leavingTiles = useRef<Map<int, Widget>>(const {});

    final workspaceFocusScopeNode = useFocusScopeNode(
      debugLabel: 'WorkspaceScope',
    );

    // Only the selected workspace of the screen the compositor reports as
    // focused may take focus. Every monitor mounts its own selected workspace
    // and the launcher's search field autofocuses, so without the screen gate
    // they all grab focus on mount and the last one wins: at startup that is an
    // arbitrary monitor, not the one the compositor gave the keyboard, which
    // leaves its actions and shortcuts dead until it is clicked.
    //
    // `platformFocusedScreen` (not `focusedScreen`) is the gate: it stays null
    // until the compositor's monitor layout is known, so no screen can grab
    // focus from a persisted fallback and pin the wrong monitor at startup.
    final isFocusedScreen =
        ref.watch(platformFocusedScreenProvider) == CurrentScreenId.of(context);
    final workspaceCanFocus = isSelected && isFocusedScreen;

    // Nor may it take the keyboard from a prompt over the screens, which its
    // monitor taking the keyboard back must give it to. Only the selected
    // workspace can take it, so the others need not follow this.
    final promptHoldsKeyboard = usePromptHoldsKeyboard(enabled: isSelected);

    // `FocusScope.autofocus` only fires once per element lifetime (its flag is
    // reset only when the widget is deactivated). Reversing the workspace
    // hotkey mid-animation returns to a page that is still alive, so autofocus
    // no-ops while the workspace we leave loses focus, parking focus on the
    // root scope where the screen shortcuts no longer fire. Request focus
    // explicitly every time this workspace becomes selected instead.
    //
    // Not under an open overview: it holds the keyboard, and its screen taking
    // the keyboard back must give it to the overview. Once it (or a prompt)
    // closes, the selected tile takes the keyboard (see `WorkspaceFocusable` below).
    useEffect(() {
      if (workspaceCanFocus && !overviewDisplayed && !promptHoldsKeyboard) {
        workspaceFocusScopeNode.requestFocus();
      }
      return null;
    }, [workspaceCanFocus]);

    // A tile selected otherwise keeps the keyboard, whatever the pointer was
    // moved onto before (while the overview covered the tiles, say).
    final selectedTile =
        workspaceState.selectedIndex < workspaceState.applicationTiles.length
        ? workspaceState.applicationTiles[workspaceState.selectedIndex]
        : null;
    useEffect(() {
      if (isSelected) {
        TilesFollowMouse.settle();
      }
      return null;
    }, [isSelected, selectedTile]);

    final appLauncher = ApplicationLauncherTileable(
      workspaceId: workspaceId,
      isSelected:
          workspaceState.selectedIndex ==
          workspaceState.applicationTiles.length,
      onSelect: (item) {
        final options = ref
            .read(workspaceStateProvider(workspaceId))
            .launchOptions;
        final newWindowId = switch (item) {
          LauncherApplication(:final entry) =>
            windowManager.createApplicationTileForDesktopEntry(
              entry,
              options: options,
            ),
          LauncherItem(:final nativeState) => windowManager.createNativeWindow(
            nativeState!,
            launchedOn: item is LauncherBookmark ? item.nativeState : null,
            persistent: options.persistent,
            private: options.private,
          ),
        };
        // An installed application starts at once, as a native one opens:
        // the tile shows it starting, then its window. So does a page, which
        // has a window of its own.
        final startsWindow = switch (item) {
          LauncherApplication(:final id) =>
            nativeApplicationForAppId(id) == null,
          LauncherItem(:final nativeState) => nativeState is BrowserNativeState,
        };
        if (startsWindow) {
          ref.read(startingTilesProvider.notifier).request(newWindowId);
        }

        ref
            .read(workspaceStateProvider(workspaceId).notifier)
            .addWindow(newWindowId, selectWindow: true);
        return newWindowId;
      },
    );

    final tileableList = <Tileable>[];
    for (final (index, windowId) in workspaceState.applicationTiles.indexed) {
      tileableList.add(
        ApplicationTileable(
          windowId: windowId,
          isSelected: workspaceState.selectedIndex == index,
          onGrabFocus: () => ref
              .read(workspaceStateProvider(workspaceId).notifier)
              .setSelectedIndex(index),
        ),
      );
    }
    tileableList.add(appLauncher);

    // Which tiles show an open native application, by index.
    final nativeOpen = [
      for (final windowId in workspaceState.applicationTiles)
        ref.watch(
          applicationTileStateProvider(
            windowId,
          ).select((window) => window.native?.isOpen ?? false),
        ),
    ];

    // Emphasize the focused tile only when it shares the screen with others.
    final focusIndicator = ref.watch(focusIndicatorSettingProvider);
    final showsFocusIndicator = workspaceState.visibleLength > 1;
    final grayscaleUnfocused =
        showsFocusIndicator && focusIndicator == FocusIndicator.grayscale;
    // The border marks a slot, not the tile sliding through it while a tile
    // is held, so it is hidden meanwhile; it keeps its gap so no tile moves.
    final (isGrabbing, landingGap) = ref.watch(
      tileGrabControllerProvider.select(
        (grab) => (
          grab != null,
          grab != null && grab.settling
              ? tileGapIndex(
                  workspaceId: workspaceId,
                  windowList: workspaceState.applicationTiles,
                  heldWindowId: grab.windowId,
                  target: grab.target,
                )
              : null,
        ),
      ),
    );
    // A tile of this workspace is opening with a launch morph.
    final isLaunching = ref.watch(
      launchMorphsProvider.select(
        (morphs) => workspaceState.applicationTiles.any(morphs.containsKey),
      ),
    );

    // When the window list changes, the tiles that move start at the slot
    // they came from: a page that was off screen (and so never built) has no
    // position of its own, and would otherwise jump into place. A removed
    // tile is drawn in its slot until the tile taking it has slid over it.
    final previous = previousState.value;
    final previousList =
        previous != null &&
            previous.applicationTiles != workspaceState.applicationTiles
        ? previous.applicationTiles
        : null;
    // Tiles removed before the leading one shown move the view back with the
    // tiles after them (see `WorkspaceState.removeWindow`), so the tiles on
    // screen stay put instead of sliding.
    final viewShift = previous != null && previousList != null
        ? previous.firstVisibleIndex - workspaceState.firstVisibleIndex
        : 0;
    if (previous != null && previousList != null) {
      // A held tile is already drawn flying to its destination.
      leavingTiles.value = isGrabbing
          ? const {}
          : _leavingTiles(ref, previous, workspaceState.applicationTiles);
    }
    previousState.value = workspaceState;

    double? initialDisplayIndexFor(Tileable tileable) {
      if (previousList == null) return null;
      final index = tileable is ApplicationTileable
          ? previousList.indexOf(tileable.windowId)
          : previousList.length;
      return index < 0 ? null : (index - viewShift).toDouble();
    }

    final selectionIndicator =
        showsFocusIndicator && focusIndicator == FocusIndicator.border
        ? SlidingSelectionIndicator(
            color: isGrabbing
                ? Colors.transparent
                : Theme.of(context).colorScheme.primary,
          )
        : null;

    // Selects the tile the pointer crossed into, as a press on it would.
    void focusTileUnderPointer(int index) {
      final screenId = CurrentScreenId.of(context);
      if (ref.read(focusedScreenProvider) != screenId) {
        ref.read(focusedScreenProvider.notifier).takeKeyboard(screenId);
      }
      ref
          .read(workspaceStateProvider(workspaceId).notifier)
          .setSelectedIndex(index);
    }

    return CurrentWorkspaceId(
      workspaceId: workspaceId,
      // While the overview covers the screen it holds the keyboard; closing
      // it hands the keyboard back to the selected tile, not just to this
      // workspace's scope.
      child: WorkspaceFocusable(
        canFocus:
            workspaceCanFocus && !overviewDisplayed && !promptHoldsKeyboard,
        child: Actions(
          actions: {
            // The workspace owns the horizontal axis: tileables are laid out in
            // a row. Vertical navigation belongs to the enclosing screen (its
            // workspaces), so it is forwarded upwards.
            NavigateIntent: CallbackAction<NavigateIntent>(
              onInvoke: (intent) {
                final notifier = ref.read(
                  workspaceStateProvider(workspaceId).notifier,
                );
                switch (intent.direction) {
                  case NavigationDirection.left:
                    notifier.selectAdjacentTileable(-1);
                  case NavigationDirection.right:
                    notifier.selectAdjacentTileable(1);
                  case NavigationDirection.up:
                  case NavigationDirection.down:
                    if (context.mounted) {
                      Actions.maybeInvoke(context, intent);
                    }
                }
                return null;
              },
            ),
            MoveIntent: CallbackAction<MoveIntent>(
              onInvoke: (intent) {
                final notifier = ref.read(
                  workspaceStateProvider(workspaceId).notifier,
                );
                switch (intent.direction) {
                  case NavigationDirection.left:
                    notifier.moveSelectedWindowLeft();
                  case NavigationDirection.right:
                    notifier.moveSelectedWindowRight();
                  case NavigationDirection.up:
                  case NavigationDirection.down:
                    if (context.mounted) {
                      Actions.maybeInvoke(context, intent);
                    }
                }
                return null;
              },
            ),
            ChangeVisibleTileCountIntent:
                CallbackAction<ChangeVisibleTileCountIntent>(
                  onInvoke: (intent) {
                    ref
                        .read(workspaceStateProvider(workspaceId).notifier)
                        .changeVisibleLength(intent.delta);
                    return null;
                  },
                ),
            CloseIntent: CallbackAction<CloseIntent>(
              onInvoke: (_) {
                final tileable = tileableList[workspaceState.selectedIndex];
                if (tileable is ApplicationTileable) {
                  ref
                      .read(
                        applicationTileStateProvider(
                          tileable.windowId,
                        ).notifier,
                      )
                      .closeWindow();
                }

                return null;
              },
            ),
          },
          child: FocusScope(
            node: workspaceFocusScopeNode,
            onFocusChange: (value) {
              focusLog.info('Focus changed $value for Workspace $workspaceId');
            },
            autofocus: workspaceCanFocus,
            // Only the selected workspace of the focused screen may take focus;
            // an unselected one must not steal it, and neither must one on a
            // monitor the compositor has not focused.
            //
            // It is set explicitly because a `FocusScopeNode` reports
            // `descendantsAreFocusable` as `canRequestFocus &&
            // _descendants...`, and `Focus` writes that getter straight back
            // into the node. Leaving it unset would latch it to false once the
            // workspace is deselected, never restoring it and making the
            // launcher search and window placeholders unreachable.
            canRequestFocus: workspaceCanFocus,
            descendantsAreFocusable: workspaceCanFocus,
            // A workspace-local overlay hosts the tileable notification popups
            // so they are clipped and scrolled by the workspace instead of
            // floating above the whole shell from the root overlay.
            child: Overlay.wrap(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Its selection line is on its bottom edge, which zen
                  // mode leaves in view.
                  ZenCollapse(
                    collapsed: zenMode,
                    axis: Axis.vertical,
                    extent: panelSize,
                    alignment: Alignment.bottomCenter,
                    child: FocusScope(
                      canRequestFocus: false,
                      descendantsAreFocusable: false,
                      child: WorkspacePanel(
                        tileableList: tileableList,
                        visibleLength: workspaceState.visibleLength,
                        onVisibleLengthChange: (value) {
                          ref
                              .read(
                                workspaceStateProvider(workspaceId).notifier,
                              )
                              .setVisibleLength(value);
                        },
                      ),
                    ),
                  ),
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        SlidingContainer(
                          // A released tile is landing here: bring its gap into
                          // view (with a single tile shown, the shown one
                          // slides out), so the tile is already shown once
                          // selected.
                          index: landingGap ?? workspaceState.selectedIndex,
                          visible: workspaceState.visibleLength,
                          firstVisibleIndex: workspaceState.firstVisibleIndex,
                          onIndexChanged: (nextIndex) {
                            ref
                                .read(
                                  workspaceStateProvider(workspaceId).notifier,
                                )
                                .setSelectedIndex(nextIndex);
                          },
                          onFirstVisibleIndexChanged: (firstVisibleIndex) {
                            ref
                                .read(
                                  workspaceStateProvider(workspaceId).notifier,
                                )
                                .setFirstVisibleIndex(firstVisibleIndex);
                          },
                          isSwipeEnabled:
                              CurrentScreenId.of(context) ==
                                  ref.watch(placementScreenProvider) &&
                              isSelected &&
                              !overviewDisplayed,
                          selectionIndicator: selectionIndicator,
                          // A held tile finds its gap from the row's geometry.
                          viewportMetaData: (scrollOffset) => TileRowMarker(
                            workspaceId: workspaceId,
                            visible: workspaceState.visibleLength,
                            scrollOffset: scrollOffset,
                          ),
                          // Tiles sliding aside for a held tile may come from
                          // off screen, and the launcher slides off it when a
                          // launched tile takes its place.
                          buildsNeighbors: isGrabbing || isLaunching,
                          // A native application is its widgets: unbuilt off
                          // screen, it would come back listing and decoding
                          // everything again. A client's window lives in its
                          // own process, and needs no such thing.
                          keepsPageAlive: (page) =>
                              page < nativeOpen.length && nativeOpen[page],
                          children: [
                            // Always wrapped, even when not filtering, so
                            // changing the setting or the selection never
                            // remounts a tile. Keyed by window, so a tile keeps
                            // its state (and its slide) when it is reordered.
                            for (final (index, tileable)
                                in tileableList.indexed)
                              TileDropSlot(
                                key: tileable is ApplicationTileable
                                    ? ValueKey(tileable.windowId)
                                    : const ValueKey('application-launcher'),
                                workspaceId: workspaceId,
                                index: index,
                                windowId: tileable is ApplicationTileable
                                    ? tileable.windowId
                                    : null,
                                initialDisplayIndex: initialDisplayIndexFor(
                                  tileable,
                                ),
                                leaving: leavingTiles.value[index],
                                viewShift: viewShift,
                                child: FollowedTile(
                                  // One sliding out keeps its selection.
                                  enabled: isSelected,
                                  onFocus: () => focusTileUnderPointer(index),
                                  child: _FocusSaturation(
                                    desaturated:
                                        grayscaleUnfocused &&
                                        index != workspaceState.selectedIndex,
                                    child: tileable,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        // Above the row: the launcher slides aside under it.
                        Positioned.fill(
                          child: LaunchMorphLayer(
                            windowIds: workspaceState.applicationTiles,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How much an unfocused tile is darkened on top of the grayscale, so the
/// effect still reads on apps that are already gray.
const _unfocusedDim = 0.20;

/// Fades [child] to a dimmed grayscale while [desaturated].
class _FocusSaturation extends StatelessWidget {
  const _FocusSaturation({required this.desaturated, required this.child});

  final bool desaturated;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    // 0 is untouched, 1 is fully desaturated and dimmed.
    tween: Tween(end: desaturated ? 1 : 0),
    duration: const Duration(milliseconds: 200),
    curve: Curves.easeInOut,
    builder: (context, amount, child) => SaturationFilter(
      saturation: 1 - amount,
      brightness: 1 - _unfocusedDim * amount,
      child: child,
    ),
    child: child,
  );
}

/// The faces of the tiles removed from [previous] to give [windowList], by
/// the slot they leave.
///
/// The removed tiles are still mounted while the workspace rebuilds, so their
/// state is still alive; one whose state is gone was not displayed.
Map<int, Widget> _leavingTiles(
  WidgetRef ref,
  Workspace previous,
  IList<ApplicationTileId> windowList,
) {
  final leaving = <int, Widget>{};
  var removedBefore = 0;
  for (final (index, windowId) in previous.applicationTiles.indexed) {
    if (windowList.contains(windowId)) continue;
    final provider = applicationTileStateProvider(windowId);
    // One before the leading tile shown was off screen: the view moves back
    // over its slot, and no tile slides over its face.
    if (index >= previous.firstVisibleIndex && ref.exists(provider)) {
      // The tiles after it moved back one slot per removal before them.
      leaving[index - removedBefore] = TileRemovalGhost(
        // A fresh key per removal: a covered face is never drawn again.
        key: UniqueKey(),
        window: ref.read(provider),
        focused: previous.selectedIndex == index,
      );
    }
    removedBefore++;
  }
  return leaving;
}
