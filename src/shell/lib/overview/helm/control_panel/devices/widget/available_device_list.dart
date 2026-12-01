import 'dart:async';

import 'package:bluez/bluez.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/model/bluetooth_request.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_discovery.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_manager.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/provider/bluetooth_requests.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/widget/bluetooth_device_icon.dart';
import 'package:shell/overview/helm/control_panel/devices/provider/devices.dart';
import 'package:shell/overview/helm/control_panel/devices/widget/device_row.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// Whether the adapters are searching, or about to. Watched by the opened
/// list only: it starts the search.
bool isSearchingDevices(WidgetRef ref) =>
    ref.watch(bluetoothDiscoveryProvider).isLoading ||
    (ref.watch(bluetoothManagerProvider).value?.discovering ?? false);

/// The devices that are paired but not connected, then those in range to pair
/// with, under the opened header; searching as long as it is shown. A tap
/// connects to or pairs with a device, what the pairing asks opening under it,
/// and the card closes once it is connected.
///
/// It says so when Bluetooth is off, while the search has found nothing yet,
/// and when it found nothing.
///
/// Flexible: it is a direct child of the opened header's column.
class AvailableDeviceList extends ConsumerWidget {
  const AvailableDeviceList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final isOn = ref.watch(bluetoothManagerProvider).value?.powered ?? false;
    final isSearching = isSearchingDevices(ref);
    final paired = ref.watch(pairedBluetoothDevicesProvider);
    final available = ref.watch(availableBluetoothDevicesProvider);
    final requests = ref.watch(bluetoothRequestsProvider);
    final notifier = ref.read(bluetoothRequestsProvider.notifier);
    final isPairing = requests.values.any(
      (request) => request.activity == BluetoothActivity.pairing,
    );

    /// Runs [request], closing the card once [device] is connected.
    Future<void> run(BlueZDevice device, Future<bool> request) async {
      // Found first: a device that is paired leaves its group, and its tile
      // with it.
      final container = ExpandableContainer.maybeOf(context);
      if (!await request || !context.mounted) return;
      // Paired, but connecting failed: the row says why.
      if (ref.read(bluetoothRequestsProvider)[device.address]?.failure ==
          null) {
        container?.collapse();
      }
    }

    final children = !isOn
        ? [_Message(l10n.bluetoothIsOff)]
        : [
            if (paired.isNotEmpty) ...[
              _GroupTitle(l10n.pairedDevices),
              for (final device in paired)
                _PairedDeviceTile(
                  key: ValueKey(device.address),
                  device: device,
                  request: requests[device.address],
                  onConnect: () =>
                      unawaited(run(device, notifier.connect(device))),
                  onForget: () => unawaited(notifier.forget(device)),
                ),
              _GroupTitle(l10n.availableDevices),
            ],
            if (available.isEmpty)
              _Message(
                isSearching ? l10n.searchingDevices : l10n.noDevicesFound,
              ),
            for (final device in available)
              _AvailableDeviceTile(
                key: ValueKey(device.address),
                device: device,
                request: requests[device.address],
                onPair: isPairing
                    ? null
                    : () => unawaited(run(device, notifier.pair(device))),
                onAnswer: (code) => notifier.answer(device.address, code),
                onCancel: () => unawaited(notifier.cancelPairing(device)),
              ),
          ];
    // A shade lighter than the opened card; a Material, not a ColoredBox, so
    // the rows' ink paints on it, inside the Flexible.
    return Flexible(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: ListView(shrinkWrap: true, children: children),
      ),
    );
  }
}

class _GroupTitle extends StatelessWidget {
  const _GroupTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Text(
      message,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodyMedium,
    ),
  );
}

/// A device that is paired but not connected.
class _PairedDeviceTile extends StatelessWidget {
  const _PairedDeviceTile({
    required this.device,
    required this.request,
    required this.onConnect,
    required this.onForget,
    super.key,
  });

  final BlueZDevice device;
  final BluetoothRequest? request;
  final VoidCallback onConnect;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final failure = request?.failure;
    final activity = request?.activity;
    final isBusy = request != null && failure == null;
    final subtitle = activity == BluetoothActivity.connecting
        ? l10n.connectingNetwork
        : failure == null
        ? null
        : bluetoothFailureLabel(l10n, failure);
    return ListTile(
      leading: BluetoothDeviceIcon(device.icon),
      title: Text(device.alias, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: failure != null
                  ? TextStyle(color: Theme.of(context).colorScheme.error)
                  : null,
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          if (isBusy)
            const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 3),
            )
          else
            IconButton(
              tooltip: l10n.connectNetwork,
              visualDensity: VisualDensity.compact,
              iconSize: 20,
              onPressed: onConnect,
              icon: const ShellIcon(MdiIcons.bluetoothConnect),
            ),
          ForgetDeviceMenu(enabled: !isBusy, onForget: onForget),
        ],
      ),
      onTap: isBusy ? null : onConnect,
    );
  }
}

class _AvailableDeviceTile extends StatelessWidget {
  const _AvailableDeviceTile({
    required this.device,
    required this.request,
    required this.onPair,
    required this.onAnswer,
    required this.onCancel,
    super.key,
  });

  final BlueZDevice device;
  final BluetoothRequest? request;

  /// `null` while a device is being paired.
  final VoidCallback? onPair;
  final ValueChanged<String> onAnswer;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final request = this.request;
    final prompt = request?.prompt;
    final failure = request?.failure;
    final activity = request?.activity;
    final subtitle = switch (activity) {
      BluetoothActivity.pairing => l10n.pairingDevice,
      BluetoothActivity.connecting => l10n.connectingNetwork,
      BluetoothActivity.disconnecting ||
      null => failure == null ? null : bluetoothFailureLabel(l10n, failure),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: BluetoothDeviceIcon(device.icon),
          title: Text(
            device.alias,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: subtitle == null
              ? null
              : Text(
                  subtitle,
                  style: failure != null
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
          trailing: activity == null
              ? const ShellIcon(MdiIcons.plus)
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    const SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    ),
                    if (activity == BluetoothActivity.pairing)
                      IconButton(
                        tooltip: l10n.cancel,
                        onPressed: onCancel,
                        icon: const ShellIcon(MdiIcons.close),
                      ),
                  ],
                ),
          onTap: onPair,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: prompt == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: switch (prompt) {
                    PairingConfirmation(:final code) => _CodeRow(
                      label: l10n.pairingConfirmCode,
                      code: code,
                      onConfirm: () => onAnswer(code),
                    ),
                    PairingCodeDisplay(:final code) => _CodeRow(
                      label: l10n.pairingTypeCode,
                      code: code,
                    ),
                    PairingCodeEntry() => _CodeField(
                      prompt: prompt,
                      onSubmitted: onAnswer,
                    ),
                  },
                ),
        ),
      ],
    );
  }
}

/// A pairing code, with a button when it is to be confirmed ([onConfirm]).
class _CodeRow extends StatelessWidget {
  const _CodeRow({required this.label, required this.code, this.onConfirm});

  final String label;
  final String code;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      spacing: 16,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: theme.textTheme.bodyMedium),
              Text(
                code,
                style: theme.textTheme.headlineSmall?.copyWith(
                  letterSpacing: 4,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
        if (onConfirm != null)
          FilledButton(
            autofocus: true,
            onPressed: onConfirm,
            child: Text(context.l10n.pairDevice),
          ),
      ],
    );
  }
}

/// The field of a code the device gives.
class _CodeField extends HookWidget {
  const _CodeField({required this.prompt, required this.onSubmitted});

  final PairingCodeEntry prompt;
  final ValueChanged<String> onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final controller = useTextEditingController();
    final code = useValueListenable(controller).text;
    void submit() {
      if (prompt.isValid(controller.text)) onSubmitted(controller.text);
    }

    return Row(
      spacing: 16,
      children: [
        Expanded(
          child: TextField(
            controller: controller,
            autofocus: true,
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(hintText: l10n.pairingEnterCode),
          ),
        ),
        IconButton.filledTonal(
          tooltip: l10n.pairDevice,
          onPressed: prompt.isValid(code) ? submit : null,
          icon: const ShellIcon(MdiIcons.bluetoothConnect),
        ),
      ],
    );
  }
}
