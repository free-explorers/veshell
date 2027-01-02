import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/monitor/model/monitor_configuration.serializable.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/monitor/widget/current_screen_id.dart';
import 'package:shell/notification/widget/notification_area.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/available_screen_list.dart';
import 'package:shell/screen/provider/hidden_applications_notice.dart';
import 'package:shell/screen/provider/monitor_for_screen.dart';
import 'package:shell/screen/provider/open_application_count.dart';
import 'package:shell/screen/provider/screen_label.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/screen/provider/screen_slot.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/screen/provider/slot_navigation.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/number_picker.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/status_bar/model/status_bar_style.dart';
import 'package:shell/status_bar/provider/status_bar_settings.dart';
import 'package:shell/theme/provider/theme.dart';

class ScreenConfigurationMenu extends HookConsumerWidget {
  const ScreenConfigurationMenu({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final menuController = useMemoized(MenuController.new);
    final monitorName = CurrentMonitorName.of(context);
    final screenId = CurrentScreenId.of(context);

    final screenConfiguration = ref.watch(
      monitorConfigurationStateProvider(monitorName),
    );
    // Applications running on screens no monitor shows, which would otherwise
    // go unnoticed.
    final hiddenOpenApplicationCount = ref.watch(
      hiddenOpenApplicationCountProvider,
    );
    final colorScheme = Theme.of(context).colorScheme;
    return MenuAnchor(
      controller: menuController,
      style: const MenuStyle(alignment: AlignmentDirectional.bottomEnd),
      alignmentOffset: const Offset(4, -44),
      menuChildren: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: Text(
                  context.l10n.screens,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              NumberPicker(
                allowKeyboardInput: false,
                value: screenConfiguration.screenList.length,
                minValue: 1,
                onValueChange: (value) {
                  final notifier = ref.read(
                    monitorConfigurationStateProvider(monitorName).notifier,
                  );
                  if (value > screenConfiguration.screenList.length) {
                    notifier.addScreen();
                  } else {
                    notifier.removeLastScreenConfiguration();
                  }
                },
              ),
              IconButton(
                onPressed: () {
                  ref
                      .read(
                        monitorConfigurationStateProvider(monitorName).notifier,
                      )
                      .setDisplayMode(switch (screenConfiguration.displayMode) {
                        ScreenDisplayMode.splitVertical =>
                          ScreenDisplayMode.splitHorizontal,
                        ScreenDisplayMode.splitHorizontal =>
                          ScreenDisplayMode.splitVertical,
                      });
                },
                icon: RotatedBox(
                  quarterTurns: switch (screenConfiguration.displayMode) {
                    ScreenDisplayMode.splitVertical => 0,
                    ScreenDisplayMode.splitHorizontal => 1,
                  },
                  child: const ShellIcon(MdiIcons.viewAgenda),
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        SizedBox(
          width: 500,
          height: 300,
          child: ScreenPicker(
            currentScreenId: screenId,
            onScreenTicked: (tickedScreenId, {required ticked}) {
              final notifier = ref.read(
                monitorConfigurationStateProvider(monitorName).notifier,
              );
              if (ticked) {
                notifier.mergeScreen(tickedScreenId, targetScreenId: screenId);
              } else {
                notifier.unmergeScreen(tickedScreenId);
              }
            },
            onScreenSelected: (newScreenId) {
              final slot = ref.read(screenSlotProvider(screenId));
              if (slot != null && slot.shows(newScreenId)) {
                // Merged here already: it only comes into view.
                ref.read(slotNavigationProvider).activate(newScreenId);
              } else {
                ref
                    .read(
                      monitorConfigurationStateProvider(monitorName).notifier,
                    )
                    .showScreenInPlaceOf(screenId, newScreenId);
              }
              menuController.close();
            },
          ),
        ),
      ],
      child: NotificationArea(
        channel: screenMenuNotificationChannel(
          ref.watch(mainScreenIdProvider(screenId)),
        ),
        anchor: NotificationAnchor.rightUpwards,
        child: IconButton(
          constraints: const BoxConstraints(
            minWidth: panelSize,
            minHeight: panelSize,
          ),
          style: IconButton.styleFrom(
            shape: const RoundedRectangleBorder(),
            iconSize: 24,
            padding: EdgeInsets.zero,
          ),
          onPressed: () {
            if (menuController.isOpen) {
              menuController.close();
              return;
            }
            // The menu tells it, and opens where the notice is.
            ref.read(hiddenApplicationsNoticeProvider.notifier).dismiss();
            menuController.open();
          },
          icon: Badge(
            isLabelVisible: hiddenOpenApplicationCount > 0,
            label: Text('$hiddenOpenApplicationCount'),
            backgroundColor: colorScheme.primary,
            textColor: colorScheme.onPrimary,
            child: const ShellIcon(MdiIcons.monitorDashboard),
          ),
        ),
      ),
    );
  }
}

class ScreenPicker extends HookConsumerWidget {
  const ScreenPicker({
    required this.currentScreenId,
    required this.onScreenTicked,
    this.onScreenSelected,
    super.key,
  });

  /// The screen in view in the slot the screens are picked for.
  final ScreenId currentScreenId;

  /// Called to merge a screen into the slot, or to take it out.
  final void Function(ScreenId screenId, {required bool ticked}) onScreenTicked;
  final void Function(ScreenId screenId)? onScreenSelected;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenList = ref.watch(
      screenManagerProvider.select((value) => value.screenIds),
    );
    final shownHere =
        ref.watch(
          screenSlotProvider(
            currentScreenId,
          ).select((slot) => slot?.shownScreenIds),
        ) ??
        [currentScreenId].lock;

    return ListView.builder(
      itemCount: screenList.length + 1,
      itemBuilder: (context, index) {
        if (index == screenList.length) {
          return ListTile(
            leading: const ShellIcon(MdiIcons.plus),
            title: Text(context.l10n.createNewScreen),
            onTap: () {
              final newScreenId = ref
                  .read(screenManagerProvider.notifier)
                  .createNewScreen();
              onScreenSelected?.call(newScreenId);
            },
          );
        }
        final screenId = screenList[index];
        return ScreenListTile(
          screenId: screenId,
          selected: screenId == currentScreenId,
          ticked: shownHere.contains(screenId),
          // A slot shows one screen at least.
          onTicked: shownHere.length == 1 && shownHere.contains(screenId)
              ? null
              : (ticked) => onScreenTicked(screenId, ticked: ticked),
          onTap: () {
            onScreenSelected?.call(screenId);
          },
        );
      },
    );
  }
}

class ScreenListTile extends HookConsumerWidget {
  const ScreenListTile({
    required this.screenId,
    required this.ticked,
    required this.onTicked,
    this.onTap,
    this.selected = false,
    super.key,
  });
  final ScreenId screenId;
  final GestureTapCallback? onTap;
  final bool selected;

  /// Whether the slot shows the screen, alone or merged with others.
  final bool ticked;

  /// `null` when the tick cannot change.
  final void Function(bool ticked)? onTicked;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenLabel = ref.watch(screenLabelProvider(screenId));
    final monitorIdForScreen = ref.watch(monitorForScreenProvider(screenId));
    final openApplicationCount = ref.watch(
      openApplicationCountForScreenProvider(screenId),
    );
    final zenMode = ref.watch(screenZenModeProvider(screenId));
    final home = ref.watch(unpluggedMonitorForScreenProvider(screenId));
    final colorScheme = Theme.of(context).colorScheme;
    // What the screen's line under its label says: its monitor, the unplugged
    // one it returns to, its zen mode and its open applications.
    final annotations = [
      if (monitorIdForScreen != null) TextSpan(text: monitorIdForScreen),
      if (home != null) TextSpan(text: context.l10n.screenWasOnMonitor(home)),
      if (zenMode) TextSpan(text: context.l10n.zen),
      if (openApplicationCount > 0)
        TextSpan(
          text: context.l10n.openApplicationCount(openApplicationCount),
          // Applications running where no monitor shows them.
          style: monitorIdForScreen == null
              ? TextStyle(color: colorScheme.primary)
              : null,
        ),
    ];
    return ListTile(
      leading: Checkbox(
        value: ticked,
        semanticLabel: context.l10n.showScreenHere,
        onChanged: switch (onTicked) {
          final onTicked? => (value) => onTicked(value ?? false),
          null => null,
        },
      ),
      title: Text(screenLabel.value ?? ''),
      subtitle: annotations.isEmpty
          ? null
          : Text.rich(
              TextSpan(
                children: [
                  for (final (index, annotation) in annotations.indexed) ...[
                    if (index > 0) const TextSpan(text: ' · '),
                    annotation,
                  ],
                ],
              ),
              style: Theme.of(context).textTheme.labelSmall!.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
      selected: selected,
      onTap: onTap,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Selecting it trades places with the screen in view here.
          if (!ticked && monitorIdForScreen != null)
            const ShellIcon(MdiIcons.swapVertical),
          _ScreenOptionsButton(screenId: screenId, zenMode: zenMode),
        ],
      ),
    );
  }
}

/// A screen's options: rename it, toggle its zen mode and its status bar,
/// delete it.
class _ScreenOptionsButton extends ConsumerWidget {
  const _ScreenOptionsButton({required this.screenId, required this.zenMode});

  final ScreenId screenId;
  final bool zenMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton(
      itemBuilder: (context) {
        return [
          PopupMenuItem<void>(
            child: ListTile(
              leading: const ShellIcon(MdiIcons.pencil),
              title: Text(context.l10n.rename),
            ),
            onTap: () => unawaited(_renameScreen(context, ref, screenId)),
          ),
          PopupMenuItem<void>(
            child: ListTile(
              leading: const ShellIcon(MdiIcons.meditation),
              title: Text(context.l10n.zen),
              trailing: zenMode ? const ShellIcon(MdiIcons.check) : null,
            ),
            onTap: () {
              ref
                  .read(
                    screenStateProvider(
                      ref.read(mainScreenIdProvider(screenId)),
                    ).notifier,
                  )
                  .toggleZenMode();
            },
          ),
          // Without a status bar, there is nothing to show or hide.
          if (ref.read(statusBarSettingsProvider).style != StatusBarStyle.none)
            PopupMenuItem<void>(
              child: ListTile(
                leading: const ShellIcon(MdiIcons.informationVariantCircle),
                title: Text(context.l10n.statusBar),
                trailing: ref.read(screenShowsStatusBarProvider(screenId))
                    ? const ShellIcon(MdiIcons.check)
                    : null,
              ),
              onTap: () {
                ref
                    .read(
                      screenStateProvider(
                        ref.read(mainScreenIdProvider(screenId)),
                      ).notifier,
                    )
                    .toggleStatusBar();
              },
            ),
          PopupMenuItem<void>(
            child: ListTile(
              leading: const ShellIcon(MdiIcons.delete),
              title: Text(context.l10n.delete),
            ),
            onTap: () {
              final monitorId = ref.read(monitorForScreenProvider(screenId));
              if (monitorId != null) {
                final notifier = ref.read(
                  monitorConfigurationStateProvider(monitorId).notifier,
                );
                final slot = ref.read(screenSlotProvider(screenId));
                if (slot != null && slot.mergedScreenIds.isNotEmpty) {
                  // The screens merged with it stay.
                  notifier.unmergeScreen(screenId);
                } else {
                  notifier.replaceScreenIdByScreenId(
                    screenId,
                    ref.read(availableScreenListProvider).firstOrNull ??
                        ref
                            .read(screenManagerProvider.notifier)
                            .createNewScreen(),
                  );
                }
              }
              ref.read(screenManagerProvider.notifier).removeScreen(screenId);
            },
          ),
        ];
      },
    );
  }
}

/// Asks for a new name for [screenId], and gives it.
Future<void> _renameScreen(
  BuildContext context,
  WidgetRef ref,
  ScreenId screenId,
) async {
  // Read now: what asks may be gone once the dialog closes.
  final screen = ref.read(screenStateProvider(screenId).notifier);
  final newLabel = await showDialog<String?>(
    context: context,
    builder: (context) => const RenameScreenDialog(),
  );
  screen.setCustomLabel(newLabel);
}

class RenameScreenDialog extends HookConsumerWidget {
  const RenameScreenDialog({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final newLabel = useState<String?>(null);
    return AlertDialog(
      title: Text(context.l10n.renameScreen),
      content: TextField(
        onSubmitted: (value) => Navigator.of(context).pop(value),
        autofocus: true,
        onChanged: (value) {
          newLabel.value = value;
        },
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(context).pop();
          },
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(context).pop(newLabel.value);
          },
          child: Text(context.l10n.save),
        ),
      ],
    );
  }
}
