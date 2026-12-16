import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/monitor/model/monitor_configuration.serializable.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/monitor/widget/current_screen_id.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/available_screen_list.dart';
import 'package:shell/screen/provider/monitor_for_screen.dart';
import 'package:shell/screen/provider/open_application_count.dart';
import 'package:shell/screen/provider/screen_label.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/number_picker.dart';
import 'package:shell/shared/widget/shell_icon.dart';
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
            onScreenSelected: (newScreenId) {
              ref
                  .read(monitorConfigurationStateProvider(monitorName).notifier)
                  .showScreenInPlaceOf(screenId, newScreenId);
              menuController.close();
            },
          ),
        ),
      ],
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
        onPressed: () => menuController.isOpen
            ? menuController.close()
            : menuController.open(),
        icon: Badge(
          isLabelVisible: hiddenOpenApplicationCount > 0,
          label: Text('$hiddenOpenApplicationCount'),
          backgroundColor: colorScheme.primary,
          textColor: colorScheme.onPrimary,
          child: const ShellIcon(MdiIcons.monitorDashboard),
        ),
      ),
    );
  }
}

class ScreenPicker extends HookConsumerWidget {
  const ScreenPicker({this.currentScreenId, this.onScreenSelected, super.key});

  final ScreenId? currentScreenId;
  final void Function(ScreenId screenId)? onScreenSelected;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenList = ref.watch(
      screenManagerProvider.select((value) => value.screenIds),
    );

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
    this.onTap,
    this.selected = false,
    super.key,
  });
  final ScreenId screenId;
  final GestureTapCallback? onTap;
  final bool selected;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenLabel = ref.watch(screenLabelProvider(screenId));
    final monitorIdForScreen = ref.watch(monitorForScreenProvider(screenId));
    final openApplicationCount = ref.watch(
      openApplicationCountForScreenProvider(screenId),
    );
    final zenMode = ref.watch(
      screenStateProvider(screenId).select((screen) => screen.zenMode),
    );
    final colorScheme = Theme.of(context).colorScheme;
    // What the screen's line under its label says: its monitor, its zen mode
    // and its open applications.
    final annotations = [
      if (monitorIdForScreen != null) TextSpan(text: monitorIdForScreen),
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
      leading: selected
          ? const ShellIcon(MdiIcons.check)
          : monitorIdForScreen != null
          ? const ShellIcon(MdiIcons.swapVertical)
          : const ShellIcon(MdiIcons.radioboxBlank),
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
      trailing: PopupMenuButton(
        itemBuilder: (context) {
          return [
            PopupMenuItem<void>(
              child: ListTile(
                leading: const ShellIcon(MdiIcons.pencil),
                title: Text(context.l10n.rename),
              ),
              onTap: () async {
                final newLabel = await showDialog<String?>(
                  context: context,
                  builder: (context) => const RenameScreenDialog(),
                );
                ref
                    .read(screenStateProvider(screenId).notifier)
                    .setCustomLabel(newLabel);
              },
            ),
            PopupMenuItem<void>(
              child: ListTile(
                leading: const ShellIcon(MdiIcons.meditation),
                title: Text(context.l10n.zen),
                trailing: zenMode ? const ShellIcon(MdiIcons.check) : null,
              ),
              onTap: () {
                ref
                    .read(screenStateProvider(screenId).notifier)
                    .toggleZenMode();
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
                  var screenToUse = ref
                      .watch(availableScreenListProvider)
                      .firstOrNull;
                  screenToUse ??= ref
                      .read(screenManagerProvider.notifier)
                      .createNewScreen();

                  ref
                      .read(
                        monitorConfigurationStateProvider(monitorId).notifier,
                      )
                      .replaceScreenIdByScreenId(screenId, screenToUse);
                }
                ref.read(screenManagerProvider.notifier).removeScreen(screenId);
              },
            ),
          ];
        },
      ),
    );
  }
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
