import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/model/network_output.dart';
import 'package:shell/overview/helm/control_panel/network/provider/network_output.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The Network card's choice of the device carrying the traffic, for the
/// [devices] it shows (by address and type).
class NetworkOutputMenu extends ConsumerWidget {
  const NetworkOutputMenu(this.devices, {super.key});

  final List<(String, NetworkManagerDeviceType)> devices;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(networkOutputProvider).value;
    if (state == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    return NetworkOutputButton(
      entries: [
        for (final (address, type) in devices)
          (
            device: address,
            icon: _icon(type),
            label: type == NetworkManagerDeviceType.ethernet
                ? l10n.ethernet
                : l10n.wifi,
            subtitle: deviceSummary(l10n, ref.watch(nmDeviceProvider(address))),
            // Only a connected device has a profile to prefer.
            enabled: state.metricByDevice.containsKey(address),
          ),
      ],
      chosen: preferredOutput(state.metricByDevice),
      onSelected: (choice) =>
          unawaited(ref.read(networkOutputProvider.notifier).choose(choice)),
    );
  }

  IconData _icon(NetworkManagerDeviceType type) =>
      type == NetworkManagerDeviceType.ethernet
      ? MdiIcons.ethernet
      : MdiIcons.wifi;
}

/// A device the traffic can go through, as the menu lists it.
typedef NetworkOutputEntry = ({
  String device,
  IconData icon,
  String label,
  String subtitle,
  bool enabled,
});

/// A button naming the choice of the device carrying the traffic, [chosen]
/// (`null`: automatic), opening a menu to change it: automatic, or one of
/// [entries], the choice checked.
class NetworkOutputButton extends StatelessWidget {
  const NetworkOutputButton({
    required this.entries,
    required this.chosen,
    required this.onSelected,
    super.key,
  });

  final List<NetworkOutputEntry> entries;
  final String? chosen;

  /// Called with a device, or `null` for automatic.
  final void Function(String? device) onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // Discreet: a setting, not the card's title.
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final chosenLabel =
        entries.where((entry) => entry.device == chosen).firstOrNull?.label ??
        l10n.networkOutputAutomatic;
    PopupMenuItem<({String? device})> item({
      required String? device,
      required IconData icon,
      required String label,
      required String subtitle,
      bool enabled = true,
    }) => PopupMenuItem(
      value: (device: device),
      enabled: enabled,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        enabled: enabled,
        leading: ShellIcon(device == chosen ? MdiIcons.check : icon),
        title: Text(label),
        subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
    return PopupMenuButton<({String? device})>(
      // Rounded: the ink is painted on the card's Material, which no clip
      // here reaches.
      borderRadius: BorderRadius.circular(16),
      tooltip: l10n.networkOutput,
      onSelected: (choice) => onSelected(choice.device),
      itemBuilder: (context) => [
        item(
          device: null,
          icon: MdiIcons.arrowDecisionAuto,
          label: l10n.networkOutputAutomatic,
          subtitle: l10n.networkOutputAutomaticHint,
        ),
        for (final entry in entries)
          item(
            device: entry.device,
            icon: entry.icon,
            label: entry.label,
            subtitle: entry.subtitle,
            enabled: entry.enabled,
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              chosenLabel,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: muted),
            ),
            ShellIcon(MdiIcons.chevronDown, size: 16, color: muted),
          ],
        ),
      ),
    );
  }
}
