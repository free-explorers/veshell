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
import 'package:shell/screen/provider/screen_state.dart';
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

class WorkspaceListView extends HookConsumerWidget {
  const WorkspaceListView({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenId = CurrentScreenId.of(context);
    final screenState = ref.watch(screenStateProvider(screenId));
    final animationController = useAnimationController(
      duration: const Duration(milliseconds: 200),
      upperBound: screenState.workspaceList.length.toDouble(),
      initialValue: screenState.selectedIndex.toDouble(),
      keys: [screenState.workspaceList.length],
    );
    final dropInProgressState = useState(false);
    useEffect(() {
      animationController.animateTo(
        screenState.selectedIndex.toDouble(),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
      );
      return null;
    }, [screenState.selectedIndex]);
    // The list follows the selection: scrolling over it selects workspaces.
    final scrollController = useScrollController();
    void revealSelected() {
      if (!scrollController.hasClients) return;
      final position = scrollController.position;
      final top = screenState.selectedIndex * panelSize;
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
    }, [screenState.selectedIndex, screenState.workspaceList.length]);
    return CustomPaint(
      painter: WorkspaceIndicatorPainter(
        scrollController: scrollController,
        controller: animationController,
        index: screenState.selectedIndex.toDouble(),
        length: screenState.workspaceList.length,
        indicator: const WorkspaceIndicator(
          border: Border(right: BorderSide(width: 2, color: Colors.white)),
        ),
        disabled: dropInProgressState.value,
      ),
      // No scrollbar over the buttons each time the list follows.
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: CrossReorderableList<WorkspaceId>(
          controller: scrollController,
          physics: const NeverScrollableScrollPhysics(),
          onDropInProgress: (dropInProgress) =>
              dropInProgressState.value = dropInProgress,
          itemBuilder: (context, workspaceId) {
            return WorkspaceListButton(
              workspaceId: workspaceId,
              screenId: screenId,
            );
          },
          dataList: screenState.workspaceList.toList(),
          onListChanged: (workspaceList) {
            if (workspaceList.length < screenState.workspaceList.length) {
              final removedWorkspaceList = screenState.workspaceList
                  .where((element) => !workspaceList.contains(element))
                  .toList();
              for (final workspaceId in removedWorkspaceList) {
                ref
                    .read(screenStateProvider(screenId).notifier)
                    .removeWorkspace(workspaceId);
              }
            } else if (workspaceList.length >
                screenState.workspaceList.length) {
              final addedWorkspaceList = workspaceList
                  .where(
                    (element) => !screenState.workspaceList.contains(element),
                  )
                  .toList();
              for (final workspaceId in addedWorkspaceList) {
                ref
                    .read(screenStateProvider(screenId).notifier)
                    .insertWorkspace(
                      workspaceId,
                      workspaceList.indexOf(workspaceId),
                    );
              }
            } else {
              ref
                  .read(screenStateProvider(screenId).notifier)
                  .updateWorkspaceList(workspaceList.toIList());
            }
          },
        ),
      ),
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
    required this.length,
    required this.controller,
    required this.scrollController,
    required this.indicator,
    this.disabled = false,
  }) : super(repaint: Listenable.merge([controller, scrollController]));
  final double index;
  final int length;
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
    final ltr = index > value;
    final from = (ltr ? value.floor() : value.ceil()).clamp(
      0,
      length,
    ); // ignore_clamp_double_lint
    final to = (ltr ? from + 1 : from - 1).clamp(
      0,
      length,
    ); // ignore_clamp_double_lint

    final scrolled = scrollController.hasClients ? scrollController.offset : 0;
    Rect rectOf(int index) =>
        Rect.fromLTWH(0, panelSize * index - scrolled, panelSize, panelSize);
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
        length != old.length ||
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
                                .read(screenStateProvider(screenId).notifier)
                                .selectWorkspace(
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
