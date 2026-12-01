import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/widget/device_status.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_connection.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_access_point_list.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_manager.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/access_point_icon.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/access_point_label.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The networks a wireless device has in range, under its opened row; the
/// row closes once the device is on the network chosen.
class AvailableAccessPointList extends ConsumerWidget {
  const AvailableAccessPointList({required this.address, super.key});

  final String address;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manager = ref.read(wifiManagerProvider(address).notifier);
    final state = ref.watch(wifiManagerProvider(address));
    final device = ref.watch(nmDeviceProvider(address));
    return WifiNetworkList<
      NetworkManagerAccessPoint,
      NetworkManagerSettingsConnection
    >(
      isRadioOn: ref.watch(nmClientProvider).value?.wirelessEnabled ?? false,
      isScanning: state.isScanning,
      activeState: deviceStateLabel(context.l10n, device.state),
      networks: ref.watch(wifiAccessPointListProvider(address)),
      connectingSsid: state.connectingSsid,
      failedSsid: state.failedSsid,
      failure: state.failure,
      onConnect: (network, password) async {
        if (await manager.connect(network, password) && context.mounted) {
          ExpandableContainer.of(context).collapse();
        }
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
///    is needed), or naming the tools that can set it up.
///
/// The network being connected to shows a spinner, and the one the last
/// request failed on says why, its password field opening again when the
/// password was wrong or missing.
///
/// It says so when the radio is off, while the first scan finds nothing yet,
/// and when it found nothing.
///
/// Flexible: it is a direct child of the opened row's column.
class WifiNetworkList<A, C> extends HookWidget {
  const WifiNetworkList({
    required this.isRadioOn,
    required this.isScanning,
    required this.activeState,
    required this.networks,
    required this.onConnect,
    required this.onDisconnect,
    required this.onForget,
    this.connectingSsid,
    this.failedSsid,
    this.failure,
    super.key,
  });

  final bool isRadioOn;
  final bool isScanning;

  /// The device's connection state, shown under the active network.
  final String activeState;
  final List<WifiNetwork<A, C>> networks;
  final String? connectingSsid;
  final String? failedSsid;
  final WifiFailure? failure;

  /// Connects to a network: saved, or joined with its password; a saved
  /// one's password is replaced when one is given.
  final Future<void> Function(WifiNetwork<A, C>, String? password) onConnect;
  final Future<void> Function(WifiNetwork<A, C>) onDisconnect;
  final Future<void> Function(WifiNetwork<A, C>) onForget;

  @override
  Widget build(BuildContext context) {
    // The network whose password field is open.
    final opened = useState<String?>(null);
    // A password refused or missing opens the field, for another try; the
    // next request clears the failure, and closes the field it opened.
    useEffect(() {
      if (failure == WifiFailure.wrongPassword ||
          failure == WifiFailure.passwordNeeded) {
        opened.value = failedSsid;
      } else if (failure == null) {
        opened.value = null;
      }
      return null;
    }, [failedSsid, failure]);

    final l10n = context.l10n;
    final message = !isRadioOn
        ? l10n.wifiIsOff
        : networks.isNotEmpty
        ? null
        : isScanning
        ? l10n.searchingNetworks
        : l10n.noNetworksFound;
    // A shade lighter than the opened card; a Material, not a ColoredBox, so
    // the rows' ink paints on it, inside the Flexible.
    return Flexible(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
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
                    key: ValueKey(network.ssid),
                    network: network,
                    activeState: activeState,
                    isOpened: opened.value == network.ssid,
                    isConnecting: connectingSsid == network.ssid,
                    isBusy: connectingSsid != null,
                    failure: failedSsid == network.ssid ? failure : null,
                    onToggle: () => opened.value = opened.value == network.ssid
                        ? null
                        : network.ssid,
                    onConnect: (password) {
                      opened.value = null;
                      unawaited(onConnect(network, password));
                    },
                    onDisconnect: () => unawaited(onDisconnect(network)),
                    onForget: () => unawaited(onForget(network)),
                  );
                },
              ),
      ),
    );
  }
}

class _NetworkTile extends StatelessWidget {
  const _NetworkTile({
    required this.network,
    required this.activeState,
    required this.isOpened,
    required this.isConnecting,
    required this.isBusy,
    required this.failure,
    required this.onToggle,
    required this.onConnect,
    required this.onDisconnect,
    required this.onForget,
    super.key,
  });

  final WifiNetwork<Object?, Object?> network;
  final String activeState;
  final bool isOpened;

  /// Whether this network is being connected to.
  final bool isConnecting;

  /// Whether any network is being connected to.
  final bool isBusy;
  final WifiFailure? failure;
  final VoidCallback onToggle;
  final void Function(String? password) onConnect;
  final VoidCallback onDisconnect;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final network = this.network;
    final security = network.security;
    final isJoinable = !network.isSaved && security.isSupported;
    final failure = this.failure;
    final subtitle = isConnecting
        ? l10n.connectingNetwork
        : failure != null
        ? wifiFailureLabel(l10n, failure)
        : network.isActive
        ? activeState
        : network.isSaved
        ? l10n.savedNetwork
        : !security.isSupported
        ? l10n.wifiSecurityUnsupported
        : null;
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
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: failure != null && !isConnecting
                  ? TextStyle(color: Theme.of(context).colorScheme.error)
                  : null,
            ),
      trailing: isConnecting
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 3),
            )
          : network.isActive || network.isSaved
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
      onTap: network.isActive || isBusy
          ? null
          : network.isSaved
          ? () => onConnect(null)
          : !isJoinable
          ? null
          : security.needsPassword
          ? onToggle
          : () => onConnect(null),
    );
    // A saved network's password field only opens after it was refused.
    final hasPasswordField =
        security.needsPassword && (isJoinable || network.isSaved);
    if (!hasPasswordField) return tile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        tile,
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: isOpened && !isBusy
              ? _PasswordRow(security: security, onSubmitted: onConnect)
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// What the card says of a [failure].
String wifiFailureLabel(AppLocalizations l10n, WifiFailure failure) =>
    switch (failure) {
      WifiFailure.wrongPassword => l10n.wifiWrongPassword,
      WifiFailure.passwordNeeded => l10n.wifiPasswordNeeded,
      WifiFailure.notFound => l10n.wifiNetworkNotFound,
      WifiFailure.notAllowed => l10n.wifiNotAllowed,
      WifiFailure.failed => l10n.wifiConnectFailed,
      WifiFailure.requestFailed => l10n.wifiRequestFailed,
    };

/// The password field of a network being joined, built only while open: it
/// starts empty each time.
class _PasswordRow extends HookWidget {
  const _PasswordRow({required this.security, required this.onSubmitted});

  final WifiSecurity security;
  final void Function(String password) onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final controller = useTextEditingController();
    final password = useValueListenable(controller).text;
    final isObscured = useState(true);
    final isValid = isValidPassword(security, password);
    void submit() {
      final text = controller.text;
      if (isValidPassword(security, text)) onSubmitted(text);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              obscureText: isObscured.value,
              autofocus: true,
              onSubmitted: (_) => submit(),
              decoration: InputDecoration(
                hintText: l10n.password,
                helperText: security == WifiSecurity.psk
                    ? l10n.wifiPasswordRule
                    : null,
                suffixIcon: IconButton(
                  tooltip: isObscured.value
                      ? l10n.showPassword
                      : l10n.hidePassword,
                  icon: ShellIcon(
                    isObscured.value ? MdiIcons.eye : MdiIcons.eyeOff,
                  ),
                  onPressed: () => isObscured.value = !isObscured.value,
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          IconButton.filledTonal(
            tooltip: l10n.connectNetwork,
            onPressed: isValid ? submit : null,
            icon: const ShellIcon(MdiIcons.wifiArrowRight),
          ),
        ],
      ),
    );
  }
}
