import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/provider/notification_list.dart';
import 'package:shell/overview/helm/control_panel/audio/widget/audio_control.dart';
import 'package:shell/overview/helm/control_panel/devices/widget/devices_control.dart';
import 'package:shell/overview/helm/control_panel/display/widget/display_control.dart';
import 'package:shell/overview/helm/control_panel/media_player/widget/media_player_control.dart';
import 'package:shell/overview/helm/control_panel/network/widget/network_control.dart';
import 'package:shell/overview/helm/control_panel/system_tray/widget/system_tray_control.dart';
import 'package:shell/overview/helm/control_panel/vault/widget/vault_control.dart';
import 'package:shell/overview/helm/control_panel/widget/session_controls.dart';
import 'package:shell/overview/helm/monitoring_panel/widget/monitoring_panel.dart';
import 'package:shell/overview/helm/notification_panel/widget/notification_panel.dart';
import 'package:shell/overview/helm/widget/helm_card_anchor.dart';
import 'package:shell/overview/helm/widget/panel_column.dart';
import 'package:shell/overview/model/helm_card.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// Minimum width a single Helm column needs to lay out its cards comfortably.
const _minPanelWidth = 380.0;

/// The dashboard shown when the overview has no ephemeral window.
///
/// The layout adapts to the available space:
///  * wide enough for three columns: control, monitoring and notifications
///    side by side. The Background Apps card opens the monitoring column:
///    almost every card that comes and goes (media, tray, network devices)
///    used to pile up in the control column, which overflowed on most machines
///    while the monitoring column stayed short;
///  * tighter: control and monitoring are merged into a single column next to
///    notifications, with the session controls pinned at the bottom;
///  * narrow (small or split screens, portrait): a tab bar switches between the
///    merged column and the notifications.
class Helm extends StatelessWidget {
  const Helm({super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableColumns =
            ((constraints.maxWidth + panelGap) / (_minPanelWidth + panelGap))
                .floor();
        if (availableColumns >= 3) {
          return const _ThreeColumnLayout();
        }
        if (availableColumns == 2) {
          return const _MergedLayout();
        }
        return const _TabbedLayout();
      },
    );
  }
}

/// One Helm column as its own focus-traversal region, painted on its own.
///
/// `Tab` walks the column's controls and the directional keys cross to the
/// neighbouring column by geometry, so the dashboard is navigable as three
/// predictable regions instead of one flat focus soup.
///
/// Each monitoring sample lays the columns' row out again, and what is laid
/// out is repainted: without a boundary of its own, every column was
/// re-recorded with it, and the screen repainted across all of them where
/// only a sparkline had moved.
Widget _column(Widget child) =>
    RepaintBoundary(child: FocusTraversalGroup(child: child));

class _ThreeColumnLayout extends StatelessWidget {
  const _ThreeColumnLayout();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _column(
            const PanelColumn(
              footer: SessionControls(),
              sections: [
                mediaPlayerSection,
                displaySection,
                _audioSection,
                networkSection,
                devicesSection,
              ],
            ),
          ),
        ),
        const SizedBox(width: panelGap),
        Expanded(
          child: _column(
            const PanelColumn(
              sections: [vaultSection, systemTraySection, monitoringSection],
            ),
          ),
        ),
        const SizedBox(width: panelGap),
        Expanded(child: _column(_notificationPanel)),
      ],
    );
  }
}

class _MergedLayout extends StatelessWidget {
  const _MergedLayout();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _column(
            const PanelColumn(
              footer: SessionControls(),
              sections: [
                mediaPlayerSection,
                vaultSection,
                systemTraySection,
                displaySection,
                _audioSection,
                networkSection,
                devicesSection,
                monitoringSection,
              ],
            ),
          ),
        ),
        const SizedBox(width: panelGap),
        Expanded(child: _column(_notificationPanel)),
      ],
    );
  }
}

Widget _audioSection(WidgetRef ref) =>
    const HelmCardAnchor(card: HelmCard.volume, child: AudioControl());

const _notificationPanel = HelmCardAnchor(
  card: HelmCard.notifications,
  child: NotificationPanel(),
);

/// Shows the tab of the card the Helm is asked to reveal.
class _RevealedCardTab extends ConsumerWidget {
  const _RevealedCardTab({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenId = CurrentScreenId.maybeOf(context);
    final card = screenId == null
        ? null
        : ref.watch(
            overviewStateProvider(
              screenId,
            ).select((state) => state.revealedCard),
          );
    return HookBuilder(
      builder: (context) {
        useEffect(() {
          if (card == null) return null;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            DefaultTabController.of(
              context,
            ).animateTo(card == HelmCard.notifications ? 1 : 0);
          });
          return null;
        }, [card]);
        return child;
      },
    );
  }
}

class _TabbedLayout extends ConsumerWidget {
  const _TabbedLayout();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notificationCount = ref.watch(notificationListProvider).length;
    return DefaultTabController(
      length: 2,
      child: _RevealedCardTab(
        child: Column(
          children: [
            TabBar.secondary(
              tabs: [
                Tab(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ShellIcon(MdiIcons.tuneVertical),
                      const SizedBox(width: 8),
                      Text(context.l10n.controls),
                    ],
                  ),
                ),
                Tab(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Badge(
                        isLabelVisible: notificationCount > 0,
                        label: Text('$notificationCount'),
                        child: const ShellIcon(MdiIcons.bullhornVariant),
                      ),
                      const SizedBox(width: 8),
                      Text(context.l10n.notifications),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: panelGap),
            Expanded(
              child: TabBarView(
                children: [
                  _column(
                    const PanelColumn(
                      sections: [
                        mediaPlayerSection,
                        vaultSection,
                        systemTraySection,
                        displaySection,
                        _audioSection,
                        networkSection,
                        devicesSection,
                        monitoringSection,
                      ],
                    ),
                  ),
                  _column(_notificationPanel),
                ],
              ),
            ),
            const Divider(height: 2),
            const SizedBox(height: panelGap),
            const SessionControls(),
          ],
        ),
      ),
    );
  }
}
