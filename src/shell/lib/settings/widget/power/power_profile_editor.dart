import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/model/power_profiles_state.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/power_profiles.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// Trailing summary of the power profile: the active one's name.
class PowerProfileValue extends ConsumerWidget {
  const PowerProfileValue({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(powerProfilesProvider);
    if (profiles.isLoading && !profiles.hasValue) {
      return const SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(),
      );
    }
    final state = profiles.value;
    return Text(
      state == null
          ? context.l10n.unavailable
          : powerProfileLabel(context.l10n, state.active),
    );
  }
}

/// Picks the machine's power profile, one row each, checking the active one;
/// picking a row applies it and folds the editor.
class PowerProfileEditor extends HookConsumerWidget {
  const PowerProfileEditor({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final profiles = ref.watch(powerProfilesProvider);
    final isRefused = useState(false);
    if (profiles.isLoading && !profiles.hasValue) {
      return const LinearProgressIndicator();
    }
    final state = profiles.value;
    if (state == null) return Text(l10n.powerProfileServiceUnavailable);
    final note = powerProfileNote(l10n, state);

    Future<void> activate(String profile) async {
      final container = ExpandableContainer.maybeOf(context);
      final accepted = await ref
          .read(powerProfilesProvider.notifier)
          .activate(profile);
      if (!context.mounted) return;
      isRefused.value = !accepted;
      if (accepted) container?.collapse();
    }

    return ListView(
      shrinkWrap: true,
      children: [
        for (final profile in state.available)
          ListTile(
            leading: ShellIcon(powerProfileIcon(profile)),
            title: Text(powerProfileLabel(l10n, profile)),
            subtitle: profile == state.active && note != null
                ? Text(note)
                : null,
            trailing: profile == state.active
                ? const ShellIcon(MdiIcons.check)
                : null,
            onTap: () => activate(profile),
          ),
        if (isRefused.value)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              l10n.wifiRequestFailed,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }
}
