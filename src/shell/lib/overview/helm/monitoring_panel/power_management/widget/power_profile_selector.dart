import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/model/power_profiles_state.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/power_profiles.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The active power profile's name, and a button per profile. Nothing when
/// there is no choice: no daemon, or a single profile.
class PowerProfileSelector extends HookConsumerWidget {
  const PowerProfileSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(powerProfilesProvider).value;
    final isRefused = useState(false);
    if (state == null || state.available.length < 2) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final note = powerProfileNote(l10n, state);

    Future<void> activate(String profile) async {
      final accepted = await ref
          .read(powerProfilesProvider.notifier)
          .activate(profile);
      if (context.mounted) isRefused.value = !accepted;
    }

    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 8, top: 8),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  powerProfileLabel(l10n, state.active),
                  style: theme.textTheme.bodyLarge,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (isRefused.value)
                  Text(
                    l10n.wifiRequestFailed,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  )
                else if (note != null)
                  Text(
                    note,
                    style: theme.textTheme.labelSmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          SegmentedButton<String>(
            // Filled, as what is on elsewhere in the Helm.
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              selectedBackgroundColor: theme.colorScheme.primary,
              selectedForegroundColor: theme.colorScheme.onPrimary,
            ),
            showSelectedIcon: false,
            // A profile the daemon does not list.
            emptySelectionAllowed: true,
            segments: [
              for (final profile in state.available)
                ButtonSegment(
                  value: profile,
                  icon: ShellIcon(powerProfileIcon(profile)),
                  tooltip: powerProfileLabel(l10n, profile),
                ),
            ],
            selected: {
              if (state.available.contains(state.active)) state.active,
            },
            onSelectionChanged: (selection) {
              // Empty: the active profile's own button.
              final profile = selection.firstOrNull;
              if (profile != null) unawaited(activate(profile));
            },
          ),
        ],
      ),
    );
  }
}
