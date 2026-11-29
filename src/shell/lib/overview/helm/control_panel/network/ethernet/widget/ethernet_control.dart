import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/widget/device_status.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// A wired device's row of the Network card: its connection state, and the
/// switch that connects or disconnects it.
class EthernetDeviceRow extends ConsumerWidget {
  const EthernetDeviceRow(this.address, {super.key});
  final String address;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final device = ref.watch(nmDeviceProvider(address));
    return ListTile(
      leading: const ShellIcon(MdiIcons.ethernet),
      title: Text(context.l10n.ethernet),
      subtitle: Text(deviceStateLabel(context.l10n, device.state)),
      trailing: EthernetSwitch(address),
    );
  }
}

/// Connects or disconnects a wired device.
class EthernetSwitch extends ConsumerWidget {
  const EthernetSwitch(this.address, {super.key});
  final String address;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final device = ref.watch(nmDeviceProvider(address));
    return Switch(
      value: device.autoconnect,
      onChanged: (value) async {
        if (value) {
          await device.setAutoconnect(true);
          final client = await ref.read(nmClientProvider.future);
          await client.activateConnection(device: device);
        } else {
          await device.disconnect();
        }
      },
    );
  }
}
