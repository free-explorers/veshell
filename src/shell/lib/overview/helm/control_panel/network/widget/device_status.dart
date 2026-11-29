import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/provider/device_transfer_monitoring.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// A device's connection state, as a row of the Network card names it.
String deviceStateLabel(
  AppLocalizations l10n,
  NetworkManagerDeviceState state,
) => switch (state) {
  NetworkManagerDeviceState.unknown => l10n.unknown,
  NetworkManagerDeviceState.unavailable => l10n.unavailable,
  NetworkManagerDeviceState.disconnected => l10n.disconnected,
  NetworkManagerDeviceState.prepare => l10n.prepare,
  NetworkManagerDeviceState.config => l10n.config,
  NetworkManagerDeviceState.needAuth => l10n.needAuth,
  NetworkManagerDeviceState.ipConfig => l10n.ipConfig,
  NetworkManagerDeviceState.ipCheck => l10n.ipCheck,
  NetworkManagerDeviceState.activated => l10n.connected,
  NetworkManagerDeviceState.deactivating => l10n.deactivating,
  NetworkManagerDeviceState.failed => l10n.failed,
  NetworkManagerDeviceState.unmanaged => l10n.unmanaged,
  NetworkManagerDeviceState.secondaries => l10n.secondaries,
};

/// The upload and download speeds of every connected device of [addresses],
/// summed; "Disconnected" when none is connected.
class NetworkTransferSpeed extends ConsumerWidget {
  const NetworkTransferSpeed({required this.addresses, super.key});

  final List<String> addresses;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = Theme.of(context).textTheme.labelSmall;
    final connected = [
      for (final address in addresses)
        if (ref.watch(nmDeviceProvider(address)).state ==
            NetworkManagerDeviceState.activated)
          address,
    ];
    if (connected.isEmpty) {
      return Text(context.l10n.disconnected, style: style);
    }
    var sending = 0;
    var receiving = 0;
    for (final address in connected) {
      final transfer = ref.watch(
        deviceTransferMonitoringStateProvider(address),
      );
      sending += transfer.transferringBytesPerSecond;
      receiving += transfer.receivingBytesPerSecond;
    }
    String speed(int bytesPerSecond) =>
        context.measurement(bytesPerSecond / 1024, 'kB/s', decimalDigits: 2);
    return Row(
      children: [
        const ShellIcon(MdiIcons.arrowUp, size: 12),
        const SizedBox(width: 4),
        Text(speed(sending), style: style),
        const SizedBox(width: 8),
        const ShellIcon(MdiIcons.arrowDown, size: 12),
        const SizedBox(width: 4),
        Text(speed(receiving), style: style),
      ],
    );
  }
}
