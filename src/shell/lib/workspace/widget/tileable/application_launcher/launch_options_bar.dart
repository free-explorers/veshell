import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/labeled_switch.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/widget/display_mode_menu.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/option_fill.dart';

/// As tall as the search field beside it.
const _height = 48.0;

/// The launch options of [workspaceId], beside its launcher's search field:
/// what the next tiles launched there get a copy of (see
/// `docs/specifications/tile_options.md`).
///
/// They are part of the search field's area: a click on one leaves the
/// keyboard in the field.
class LaunchOptionsBar extends ConsumerWidget {
  const LaunchOptionsBar({required this.workspaceId, super.key});

  final WorkspaceId workspaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final options = ref.watch(
      workspaceStateProvider(
        workspaceId,
      ).select((workspace) => workspace.launchOptions),
    );
    final notifier = ref.read(workspaceStateProvider(workspaceId).notifier);
    return TextFieldTapRegion(
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _Pill(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in DisplayMode.values)
                  // Only the selected one's label gives way in a narrow tile.
                  Flexible(
                    flex: mode == options.displayMode ? 1 : 0,
                    child: _Mode(
                      icon: displayModeIcon(mode),
                      label: displayModeLabel(context, mode),
                      isSelected: mode == options.displayMode,
                      onTap: () => notifier.setLaunchOptions(
                        options.copyWith(displayMode: mode),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _Pill(
            isOn: options.persistent,
            child: LabeledSwitch(
              icon: MdiIcons.pin,
              label: context.l10n.persistentTile,
              tooltip: options.persistent
                  ? context.l10n.persistentTileOn
                  : context.l10n.persistentTileOff,
              value: options.persistent,
              onChanged: (persistent) => notifier.setLaunchOptions(
                options.copyWith(persistent: persistent),
              ),
            ),
          ),
          _Pill(
            isOn: options.private,
            child: LabeledSwitch(
              icon: MdiIcons.incognito,
              label: context.l10n.privateTile,
              tooltip: options.private
                  ? context.l10n.privateTileOn
                  : context.l10n.privateTileOff,
              value: options.private,
              onChanged: (private) =>
                  notifier.setLaunchOptions(options.copyWith(private: private)),
            ),
          ),
        ],
      ),
    );
  }
}

/// Holds the display modes, or a switch: filled as a whole while [isOn].
class _Pill extends StatelessWidget {
  const _Pill({required this.child, this.isOn = false});

  final bool isOn;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    clipBehavior: Clip.antiAlias,
    color: isOn
        ? Theme.of(context).colorScheme.primaryContainer
        : Theme.of(context).colorScheme.surface,
    shape: const StadiumBorder(),
    child: SizedBox(height: _height, child: child),
  );
}

/// A display mode; the selected one says its name.
class _Mode extends StatelessWidget {
  const _Mode({
    required this.icon,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  final Widget icon;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      inMutuallyExclusiveGroup: true,
      selected: isSelected,
      child: Tooltip(
        message: label,
        child: OptionFill(
          isOn: isSelected,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            onTap: onTap,
            child: SizedBox(
              height: _height,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(padding: const EdgeInsets.all(12), child: icon),
                  if (isSelected)
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(end: 16),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium,
                        ),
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
