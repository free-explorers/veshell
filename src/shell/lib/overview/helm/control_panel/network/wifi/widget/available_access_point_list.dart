import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/widget/device_status.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_access_point_list.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_manager.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/access_point_icon.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/access_point_label.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/widget/expandable.dart';
import 'package:shell/shared/widget/expandable_card.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The networks a wireless device has in range, in the opened Network card.
class AvailableAccessPointList extends ConsumerWidget {
  const AvailableAccessPointList({required this.address, super.key});

  final String address;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manager = ref.read(wifiManagerProvider(address).notifier);
    final device = ref.watch(nmDeviceProvider(address));
    return WifiNetworkList<
      NetworkManagerAccessPoint,
      NetworkManagerSettingsConnection
    >(
      isRadioOn: ref.watch(nmClientProvider).value?.wirelessEnabled ?? false,
      isScanning: ref.watch(wifiManagerProvider(address)).isScanning,
      activeState: deviceStateLabel(context.l10n, device.state),
      networks: ref.watch(wifiAccessPointListProvider(address)),
      onConnect: manager.connectSaved,
      onJoin: (network, password) async {
        await manager.join(network, password);
        if (context.mounted) ExpandableCard.of(context).collapse();
      },
      onDisconnect: manager.disconnect,
      onForget: manager.forget,
    );
  }
}

/// The networks in range, as [wifiNetworks] orders them:
///  * the one the device is on, with its state, Disconnect and Forget;
///  * saved ones, a tap connecting, with Forget;
///  * the others, a tap joining (opening the password field first when one
///    is needed), or naming the tool that can set it up.
///
/// It says so when the radio is off, while the first scan finds nothing yet,
/// and when it found nothing.
///
/// Flexible: it is a direct child of the opened card's column.
class WifiNetworkList<A, C> extends HookWidget {
  const WifiNetworkList({
    required this.isRadioOn,
    required this.isScanning,
    required this.activeState,
    required this.networks,
    required this.onConnect,
    required this.onJoin,
    required this.onDisconnect,
    required this.onForget,
    super.key,
  });

  final bool isRadioOn;
  final bool isScanning;

  /// The device's connection state, shown under the active network.
  final String activeState;
  final List<WifiNetwork<A, C>> networks;

  /// Connects to a saved network.
  final Future<void> Function(WifiNetwork<A, C>) onConnect;

  /// Joins a network not saved yet, with its password when it needs one.
  final Future<void> Function(WifiNetwork<A, C>, String? password) onJoin;
  final Future<void> Function() onDisconnect;
  final Future<void> Function(WifiNetwork<A, C>) onForget;

  @override
  Widget build(BuildContext context) {
    // The network whose password field is open.
    final opened = useState<String?>(null);
    final l10n = context.l10n;
    final message = !isRadioOn
        ? l10n.wifiIsOff
        : networks.isNotEmpty
        ? null
        : isScanning
        ? l10n.searchingNetworks
        : l10n.noNetworksFound;
    return Flexible(
      // A Material, not a ColoredBox: the rows' ink paints on it.
      child: Material(
        color: Colors.black12,
        child: message != null
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  message,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              )
            : ListView.builder(
                shrinkWrap: true,
                itemCount: networks.length,
                itemBuilder: (context, index) {
                  final network = networks[index];
                  return _NetworkTile(
                    network: network,
                    activeState: activeState,
                    isOpened: opened.value == network.ssid,
                    onToggle: () => opened.value = opened.value == network.ssid
                        ? null
                        : network.ssid,
                    onConnect: () => unawaited(onConnect(network)),
                    onJoin: (password) => unawaited(onJoin(network, password)),
                    onDisconnect: () => unawaited(onDisconnect()),
                    onForget: () => unawaited(onForget(network)),
                  );
                },
              ),
      ),
    );
  }
}

class _NetworkTile extends HookWidget {
  const _NetworkTile({
    required this.network,
    required this.activeState,
    required this.isOpened,
    required this.onToggle,
    required this.onConnect,
    required this.onJoin,
    required this.onDisconnect,
    required this.onForget,
  });

  final WifiNetwork<Object?, Object?> network;
  final String activeState;
  final bool isOpened;
  final VoidCallback onToggle;
  final VoidCallback onConnect;
  final void Function(String? password) onJoin;
  final VoidCallback onDisconnect;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final network = this.network;
    final security = network.security;
    final isJoinable = !network.isSaved && security.isSupported;
    final tile = ListTile(
      selected: network.isActive,
      enabled: network.isActive || network.isSaved || isJoinable,
      leading: WifiStrengthIcon(
        strength: network.strength,
        isSecured: security != WifiSecurity.open,
      ),
      title: AccessPointLabel(
        ssid: network.ssid,
        frequency: network.best.frequency,
      ),
      subtitle: switch (network) {
        WifiNetwork(isActive: true) => Text(activeState),
        WifiNetwork(isSaved: true) => Text(l10n.savedNetwork),
        _ when !security.isSupported => Text(l10n.wifiSecurityUnsupported),
        _ => null,
      },
      trailing: network.isActive || network.isSaved
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (network.isActive)
                  IconButton(
                    tooltip: l10n.disconnectNetwork,
                    icon: const ShellIcon(MdiIcons.lanDisconnect),
                    onPressed: onDisconnect,
                  ),
                if (network.isSaved)
                  PopupMenuButton<void>(
                    icon: const ShellIcon(MdiIcons.dotsVertical),
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        onTap: onForget,
                        child: Text(l10n.forgetNetwork),
                      ),
                    ],
                  ),
              ],
            )
          : null,
      onTap: network.isActive
          ? null
          : network.isSaved
          ? onConnect
          : !isJoinable
          ? null
          : security.needsPassword
          ? onToggle
          : () => onJoin(null),
    );
    if (!isJoinable || !security.needsPassword) return tile;
    return Expandable(
      isExpanded: isOpened,
      collapsed: tile,
      expanded: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          tile,
          _PasswordRow(onSubmitted: onJoin),
        ],
      ),
    );
  }
}

/// The password field of a network being joined.
class _PasswordRow extends HookWidget {
  const _PasswordRow({required this.onSubmitted});

  final void Function(String password) onSubmitted;

  @override
  Widget build(BuildContext context) {
    final controller = useTextEditingController();
    return ColoredBox(
      color: Colors.black12,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                onSubmitted: (_) => onSubmitted(controller.text),
                controller: controller,
                decoration: InputDecoration(hintText: context.l10n.password),
                obscureText: true,
                autofocus: true,
              ),
            ),
            const SizedBox(width: 16),
            IconButton(
              onPressed: () => onSubmitted(controller.text),
              icon: const ShellIcon(MdiIcons.wifiPlus),
            ),
          ],
        ),
      ),
    );
  }
}
