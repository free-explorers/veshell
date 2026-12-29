import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/launcher/model/launcher_filter.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/option_fill.dart';

/// What [workspaceId]'s launcher lists, at the head of its grid; remembered
/// with the workspace. A click on one leaves the keyboard in the search
/// field.
class LauncherFilterBar extends ConsumerWidget {
  const LauncherFilterBar({required this.workspaceId, super.key});

  final WorkspaceId workspaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final current = ref.watch(
      workspaceStateProvider(
        workspaceId,
      ).select((workspace) => workspace.launcherFilter),
    );
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final filter in LauncherFilter.values)
          Semantics(
            button: true,
            inMutuallyExclusiveGroup: true,
            selected: filter == current,
            child: OptionFill(
              isOn: filter == current,
              child: InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                canRequestFocus: false,
                onTap: () => ref
                    .read(workspaceStateProvider(workspaceId).notifier)
                    .setLauncherFilter(filter),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Text(
                    switch (filter) {
                      LauncherFilter.all => l10n.launcherAll,
                      LauncherFilter.applications => l10n.launcherApplications,
                      LauncherFilter.sites => l10n.launcherSites,
                      LauncherFilter.folders => l10n.launcherFolders,
                    },
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: filter == current
                          ? colorScheme.onPrimaryContainer
                          : colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
