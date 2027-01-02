import 'dart:math';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/screen/provider/screen_slot.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/number_picker.dart';
import 'package:shell/shared/widget/scroll_stepper.dart';
import 'package:shell/status_bar/provider/status_bar_settings.dart';
import 'package:shell/status_bar/provider/status_notch_geometry.dart';
import 'package:shell/status_bar/widget/status_notch.dart';
import 'package:shell/theme//provider/theme.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/current_workspace_id.dart';
import 'package:shell/workspace/widget/tileable/tileable.dart';
import 'package:shell/workspace/widget/tileable_list.dart';

class WorkspacePanel extends HookConsumerWidget implements PreferredSizeWidget {
  const WorkspacePanel({
    required this.tileableList,
    required this.visibleLength,
    required this.onVisibleLengthChange,
    super.key,
  });
  final List<Tileable> tileableList;
  final int visibleLength;
  final void Function(int value) onVisibleLengthChange;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // The notch is the slot's, whichever of its merged screens is in view.
    final screenId = ref.watch(
      mainScreenIdProvider(CurrentScreenId.of(context)),
    );
    final workspaceId = CurrentWorkspaceId.of(context);
    // The screen's status notch floats over the end of the panel, right after
    // the picker: hold its room there, all but what reaches over the picker.
    final notchWidth = ref.watch(
      statusNotchSizeProvider(screenId).select((size) => size.width),
    );
    final isNotchShown = ref.watch(
      statusBarSettingsProvider.select((settings) => settings.showsNotch),
    );
    final showsStatusBar = ref.watch(screenShowsStatusBarProvider(screenId));
    const edgeGap = 8.0;
    final notchRoom = isNotchShown
        ? max<double>(0, notchWidth - StatusNotch.pickerOverlap)
        : edgeGap;
    return SizedBox(
      height: preferredSize.height,
      width: preferredSize.width,
      child: Material(
        color: theme.colorScheme.brightness == Brightness.dark
            ? theme.colorScheme.surface
            : theme.colorScheme.primary,
        child: ScrollStepper(
          onStep: (direction) => ref
              .read(workspaceStateProvider(workspaceId).notifier)
              .selectAdjacentTileable(direction),
          child: Row(
            children: [
              Expanded(child: TileableListView(tileableList: tileableList)),
              NumberPicker(
                allowKeyboardInput: false,
                value: visibleLength,
                minValue: 1,
                onValueChange: onVisibleLengthChange,
              ),
              // The picker takes the room of a hidden notch as it slides out.
              TweenAnimationBuilder<double>(
                tween: Tween(end: showsStatusBar ? 1 : 0),
                duration: Durations.medium2,
                curve: Curves.easeInOutCubic,
                builder: (context, shown, _) =>
                    SizedBox(width: edgeGap + (notchRoom - edgeGap) * shown),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  // TODO: implement preferredSize to expand width
  Size get preferredSize => const Size.fromHeight(panelSize);
}
