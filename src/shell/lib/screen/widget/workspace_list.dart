import 'dart:async';
import 'dart:math' as math;

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/capture/provider/recording_workspaces.dart';
import 'package:shell/notification/provider/notification_channel.dart';
import 'package:shell/notification/provider/notification_routing.dart';
import 'package:shell/notification/widget/notification_area.dart';
import 'package:shell/notification/widget/notification_dot.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/screen_slot.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/screen/provider/slot_navigation.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/screen/widget/workspace_icon.dart';
import 'package:shell/shared/widget/cross_reorderable_list.dart';
import 'package:shell/shared/widget/multi_view_drag.dart';
import 'package:shell/theme//provider/theme.dart';
import 'package:shell/tile_grab/model/tile_drop.dart';
import 'package:shell/tile_grab/model/tile_grab_marker.dart';
import 'package:shell/tile_grab/provider/tile_grab_controller.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/tileable/application_tile/application_tile.dart';

/// The workspaces of the slot, one button each: those of its main screen, then
/// a batch for each screen merged with it, on a lighter background.
class WorkspaceListView extends HookConsumerWidget {
  const WorkspaceListView({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeScreenId = CurrentScreenId.of(context);
    final shownScreenIds =
        ref.watch(
          screenSlotProvider(
            activeScreenId,
          ).select((slot) => slot?.shownScreenIds),
        ) ??
        [activeScreenId].lock;
    final isMerged = shownScreenIds.length > 1;

    // Where each button starts in the list, and the one in view.
    final buttonTops = <double>[];
    var selectedButton = 0;
    var extent = 0.0;
    for (final screenId in shownScreenIds) {
      final (length, selectedIndex) = ref.watch(
        screenStateProvider(screenId).select(
          (screen) => (screen.workspaceList.length, screen.selectedIndex),
        ),
      );
      if (screenId == activeScreenId) {
        selectedButton = buttonTops.length + selectedIndex;
      }
      for (var index = 0; index < length; index++) {
        buttonTops.add(extent);
        extent += panelSize;
      }
    }

    final animationController = useAnimationController(
      duration: const Duration(milliseconds: 200),
      upperBound: buttonTops.length.toDouble(),
      initialValue: selectedButton.toDouble(),
      keys: [buttonTops.length],
    );
    // The screens whose batch is being reordered.
    final dropsInProgress = useState<ISet<ScreenId>>(const ISetConst({}));
    useEffect(() {
      animationController.animateTo(
        selectedButton.toDouble(),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
      );
      return null;
    }, [selectedButton]);
    // The list follows the selection: scrolling over it selects workspaces.
    // Each of the two layouts below has its controller: going from one to the
    // other, the new one attaches before the old one is gone.
    final singleScrollController = useScrollController();
    final mergedScrollController = useScrollController();
    final scrollController = isMerged
        ? mergedScrollController
        : singleScrollController;
    void revealSelected() {
      if (!scrollController.hasClients) return;
      final position = scrollController.position;
      final top = buttonTops[selectedButton];
      final offset = position.pixels
          .clamp(
            math.min<double>(top, top + panelSize - position.viewportDimension),
            top,
          )
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      unawaited(
        position.animateTo(
          offset,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeInOut,
        ),
      );
    }

    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) revealSelected();
      });
      return null;
    }, [selectedButton, buttonTops.length, shownScreenIds.length]);

    final indicator = WorkspaceIndicatorPainter(
      scrollController: scrollController,
      controller: animationController,
      index: selectedButton.toDouble(),
      tops: buttonTops.lock,
      indicator: const WorkspaceIndicator(
        border: Border(right: BorderSide(width: 2, color: Colors.white)),
      ),
      disabled: dropsInProgress.value.isNotEmpty,
    );
    _WorkspaceBatch batchOf(ScreenId screenId) => _WorkspaceBatch(
      key: ValueKey(screenId),
      screenId: screenId,
      scrollController: isMerged ? null : scrollController,
      onDropInProgress: (dropInProgress) =>
          dropsInProgress.value = dropInProgress
          ? dropsInProgress.value.add(screenId)
          : dropsInProgress.value.remove(screenId),
    );
    return CustomPaint(
      // The merged batches have a background, which would cover it.
      painter: isMerged ? null : indicator,
      foregroundPainter: isMerged ? indicator : null,
      // No scrollbar over the buttons each time the list follows.
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: isMerged
            ? SingleChildScrollView(
                controller: scrollController,
                physics: const NeverScrollableScrollPhysics(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    batchOf(shownScreenIds.first),
                    for (final screenId in shownScreenIds.skip(1))
                      Material(
                        key: ValueKey(screenId),
                        color: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerHigh,
                        // Over the buttons: the line takes no room.
                        child: DecoratedBox(
                          position: DecorationPosition.foreground,
                          decoration: BoxDecoration(
                            border: Border(
                              top: BorderSide(
                                color: Theme.of(
                                  context,
                                ).colorScheme.outlineVariant,
                              ),
                            ),
                          ),
                          child: batchOf(screenId),
                        ),
                      ),
                  ],
                ),
              )
            : batchOf(shownScreenIds.first),
      ),
    );
  }
}

/// The workspace buttons of one screen. Dragging one into the batch of another
/// screen moves the workspace there.
class _WorkspaceBatch extends ConsumerWidget {
  const _WorkspaceBatch({
    required this.screenId,
    required this.scrollController,
    required this.onDropInProgress,
    super.key,
  });

  final ScreenId screenId;

  /// Scrolls the batch when it is the whole list; `null` lays it out in full,
  /// for the list around it to scroll.
  final ScrollController? scrollController;

  final void Function(bool dropInProgress) onDropInProgress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentList = ref.watch(
      screenStateProvider(screenId).select((screen) => screen.workspaceList),
    );
    return CrossReorderableList<WorkspaceId>(
      controller: scrollController,
      shrinkWrap: scrollController == null,
      physics: const NeverScrollableScrollPhysics(),
      onDropInProgress: onDropInProgress,
      itemBuilder: (context, workspaceId) =>
          WorkspaceListButton(workspaceId: workspaceId, screenId: screenId),
      dataList: currentList.toList(),
      onListChanged: (workspaceList) {
        final notifier = ref.read(screenStateProvider(screenId).notifier);
        if (workspaceList.length < currentList.length) {
          currentList
              .where((workspaceId) => !workspaceList.contains(workspaceId))
              .forEach(notifier.removeWorkspace);
        } else if (workspaceList.length > currentList.length) {
          for (final (index, workspaceId) in workspaceList.indexed) {
            if (!currentList.contains(workspaceId)) {
              notifier.insertWorkspace(workspaceId, index);
            }
          }
        } else {
          notifier.updateWorkspaceList(workspaceList.toIList());
        }
      },
    );
  }
}

class WorkspaceIndicator extends Decoration {
  /// Create an underline style selected tab indicator.
  const WorkspaceIndicator({
    this.backgroundColor = const Color.fromRGBO(255, 255, 255, 0.1),
    this.border = const Border(),
  });
  final Color backgroundColor;

  /// The color and weight of the horizontal line drawn below the selected tab.
  final Border border;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) {
    return _WorkspaceIndicatorPainter(this, onChanged);
  }

  Rect _indicatorRectFor(Rect rect) {
    final indicator = rect;
    return indicator;
  }

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) {
    return Path()..addRect(_indicatorRectFor(rect));
  }
}

class _WorkspaceIndicatorPainter extends BoxPainter {
  _WorkspaceIndicatorPainter(this.decoration, super.onChanged);

  final WorkspaceIndicator decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    assert(configuration.size != null);
    final rect = offset & configuration.size!;
    final backgroundPaint = Paint()..color = decoration.backgroundColor;
    canvas.drawRect(rect, backgroundPaint);
    decoration.border.paint(canvas, rect);
  }
}

class WorkspaceIndicatorPainter extends CustomPainter {
  WorkspaceIndicatorPainter({
    required this.index,
    required this.tops,
    required this.controller,
    required this.scrollController,
    required this.indicator,
    this.disabled = false,
  }) : super(repaint: Listenable.merge([controller, scrollController]));
  final double index;

  /// Where each button starts in the list.
  final IList<double> tops;
  final AnimationController controller;
  final ScrollController scrollController;
  final Decoration indicator;
  final bool disabled;

  Rect? _currentRect;
  BoxPainter? _painter;
  bool _needsPaint = false;
  void markNeedsPaint() {
    _needsPaint = true;
  }

  void dispose() {
    _painter?.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (disabled) return;
    _needsPaint = false;
    _painter ??= indicator.createBoxPainter(markNeedsPaint);

    final value = controller.view.value;
    if (tops.isEmpty) return;
    final last = tops.length - 1;
    final ltr = index > value;
    final from = (ltr ? value.floor() : value.ceil()).clamp(0, last);
    final to = (ltr ? from + 1 : from - 1).clamp(0, last);

    final scrolled = scrollController.hasClients ? scrollController.offset : 0;
    Rect rectOf(int index) =>
        Rect.fromLTWH(0, tops[index] - scrolled, panelSize, panelSize);
    final fromRect = rectOf(from);
    final toRect = rectOf(to);
    _currentRect = Rect.lerp(fromRect, toRect, (value - from).abs());
    assert(_currentRect != null);

    final configuration = ImageConfiguration(size: _currentRect!.size);

    canvas.clipRect(Offset.zero & size);
    _painter!.paint(canvas, _currentRect!.topLeft, configuration);
  }

  @override
  bool shouldRepaint(WorkspaceIndicatorPainter old) {
    return _needsPaint ||
        controller != old.controller ||
        index != old.index ||
        indicator != old.indicator ||
        tops != old.tops ||
        disabled != old.disabled;
  }
}

class WorkspaceListButton extends HookConsumerWidget {
  const WorkspaceListButton({
    required this.workspaceId,
    required this.screenId,
    super.key,
  });
  final WorkspaceId workspaceId;
  final ScreenId screenId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenState = ref.watch(screenStateProvider(screenId));
    final menuController = useMemoized(MenuController.new);
    // An empty workspace has no icon to fix: it is the "+" or about to go.
    final hasMenu = ref.watch(
      workspaceStateProvider(
        workspaceId,
      ).select((workspace) => workspace.applicationTiles.isNotEmpty),
    );
    // Emptied while its menu is open: an icon picked now would do nothing.
    useEffect(() {
      if (!hasMenu) menuController.close();
      return null;
    }, [hasMenu]);
    final unreadNotifications = ref.watch(
      unreadNotificationsForWorkspaceProvider(workspaceId),
    );
    final isRecording = ref
        .watch(recordingWorkspacesProvider)
        .contains(workspaceId);
    final isGrabTarget = ref.watch(
      tileGrabControllerProvider.select(
        (grab) =>
            grab?.target == TileDropTarget.workspace(workspaceId: workspaceId),
      ),
    );

    return NotificationArea(
      channel: workspaceNotificationChannel(workspaceId),
      // A tile held with Super + drag lands at the end of this workspace.
      child: MetaData(
        metaData: TileWorkspaceButtonMarker(workspaceId),
        behavior: HitTestBehavior.translucent,
        child: ShellDragTarget<ApplicationTileable>(
          onWillAcceptWithDetails: (details) => !ref
              .read(workspaceStateProvider(workspaceId))
              .applicationTiles
              .contains(details.data.windowId),
          onAcceptWithDetails: (details) {
            ref
                .read(workspaceStateProvider(workspaceId).notifier)
                .addWindow(details.data.windowId);
          },
          builder: (context, candidateData, rejectedData) {
            final isHovered = candidateData.isNotEmpty || isGrabTarget;
            return AspectRatio(
              aspectRatio: 1,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: MenuAnchor(
                      controller: menuController,
                      // Beside the button, on the root overlay so the screen
                      // panel does not clip it.
                      useRootOverlay: true,
                      style: const MenuStyle(
                        alignment: AlignmentDirectional.topEnd,
                      ),
                      menuChildren: workspaceButtonMenuChildren(
                        context,
                        ref,
                        workspaceId,
                        screenId,
                      ),
                      child: GestureDetector(
                        onSecondaryTap: hasMenu ? menuController.open : null,
                        child: IconButton(
                          onLongPress: hasMenu ? menuController.open : null,
                          style: ButtonStyle(
                            backgroundColor: WidgetStatePropertyAll(
                              isHovered
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.primaryContainer
                                  : null,
                            ),
                            foregroundColor: WidgetStatePropertyAll(
                              isHovered
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.onPrimaryContainer
                                  : null,
                            ),
                            shape: WidgetStateProperty.all(
                              const RoundedRectangleBorder(),
                            ),
                          ),
                          onPressed: () {
                            ref
                                .read(slotNavigationProvider)
                                .select(
                                  screenId,
                                  screenState.workspaceList.indexOf(
                                    workspaceId,
                                  ),
                                );
                          },
                          icon: WorkspaceIcon(workspaceId: workspaceId),
                        ),
                      ),
                    ),
                  ),
                  if (isRecording || unreadNotifications.isNotEmpty)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: NotificationDot(
                            color: isRecording ? Colors.red : null,
                            blinking: isRecording,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
