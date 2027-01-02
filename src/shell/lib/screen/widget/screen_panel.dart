import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/notification/widget/notification_area.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/provider/screen_slot.dart';
import 'package:shell/screen/provider/slot_navigation.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/screen/widget/screen_configuration_menu.dart';
import 'package:shell/screen/widget/workspace_list.dart';
import 'package:shell/screen/widget/zen_collapse.dart';
import 'package:shell/shared/widget/scroll_stepper.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/status_bar/provider/status_bar_settings.dart';
import 'package:shell/status_bar/widget/status_bar_items.dart';
import 'package:shell/status_bar/widget/status_top_panel.dart';
import 'package:shell/status_bar/widget/status_vertical_panel.dart';
import 'package:shell/theme//provider/theme.dart';

class ScreenPanel extends HookConsumerWidget implements PreferredSizeWidget {
  const ScreenPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final screenId = CurrentScreenId.of(context);
    // The Helm button spans the status bar's top panel and the workspace
    // panel below it.
    final isTopPanelShown = ref.watch(
      statusBarSettingsProvider.select((settings) => settings.showsTopPanel),
    );
    final hasVerticalStatus = ref.watch(
      statusBarSettingsProvider.select(
        (settings) => settings.showsVerticalPanel,
      ),
    );
    final showsStatusBar = ref.watch(screenShowsStatusBarProvider(screenId));
    final zenMode = ref.watch(screenZenModeProvider(screenId));
    return Material(
      color: theme.colorScheme.surface,
      textStyle: TextStyle(color: theme.colorScheme.onSurface),
      child: ScrollStepper(
        onStep: (direction) => ref
            .read(slotNavigationProvider)
            .selectAdjacentWorkspace(screenId, direction),
        child: SizedBox(
          width: panelSize,
          child: Column(
            children: [
              // Zen mode leaves the screen panel's selection line in view; the
              // Helm button above the workspaces collapses away with the rest.
              // The top panel's band over it comes and goes with that panel.
              TweenAnimationBuilder<double>(
                tween: Tween(end: showsStatusBar ? 1 : 0),
                duration: Durations.medium2,
                curve: Curves.easeInOutCubic,
                builder: (context, shown, _) {
                  final bandHeight = isTopPanelShown
                      ? StatusTopPanel.height * shown
                      : 0.0;
                  final helmHeight = panelSize + bandHeight;
                  return ZenCollapse(
                    collapsed: zenMode,
                    axis: Axis.vertical,
                    extent: helmHeight,
                    alignment: Alignment.bottomCenter,
                    visibleExtent: 0,
                    child: NotificationArea(
                      channel: screenId,
                      child: Stack(
                        children: [
                          IconButton.filled(
                            constraints: BoxConstraints(
                              minWidth: panelSize,
                              minHeight: helmHeight,
                            ),
                            style: IconButton.styleFrom(
                              backgroundColor:
                                  theme.colorScheme.primaryContainer,
                              foregroundColor:
                                  theme.colorScheme.onPrimaryContainer,
                              shape: const RoundedRectangleBorder(),
                              iconSize: 24,
                              // The icon stays centered on the workspace panel's row,
                              // below the top panel's band.
                              padding: EdgeInsets.only(top: bandHeight),
                            ),
                            onPressed: () {
                              ref
                                  .read(
                                    overviewStateProvider(
                                      CurrentScreenId.of(context),
                                    ).notifier,
                                  )
                                  .toggle();
                            },
                            icon: const ShellIcon(MdiIcons.shipWheel),
                          ),
                          // The top panel's band carries on over the button.
                          if (bandHeight > 0)
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              height: bandHeight,
                              child: IgnorePointer(
                                child: ColoredBox(color: statusBarShade(theme)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) => Column(
                    children: [
                      const Expanded(child: WorkspaceListView()),
                      if (hasVerticalStatus)
                        ConstrainedBox(
                          // The workspaces keep half of a short screen.
                          constraints: BoxConstraints(
                            maxHeight: constraints.maxHeight / 2,
                          ),
                          // Hidden, it sinks behind the screen menu. Zen mode
                          // takes it out with the whole panel.
                          child: ZenCollapse(
                            collapsed: !showsStatusBar,
                            axis: Axis.vertical,
                            // Nothing of it stays in view.
                            extent: panelSize,
                            visibleExtent: 0,
                            alignment: Alignment.topCenter,
                            child: const StatusVerticalPanel(),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const ScreenConfigurationMenu(),
            ],
          ),
        ),
      ),
    );
  }

  @override
  // TODO: implement preferredSize to expand height
  Size get preferredSize => const Size.fromWidth(panelSize);
}
