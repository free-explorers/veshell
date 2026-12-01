import 'dart:async';

import 'package:nm/nm.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_connection.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_manager_state.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/provider/wifi_access_point_list.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_devices.dart';

part 'wifi_manager.g.dart';

/// How long a scan may take before the card stops waiting for its results.
const _scanTimeout = Duration(seconds: 20);

/// How long a connection may take to come up before the card gives up on it
/// (NetworkManager itself waits longer for a secret no agent provides).
const _connectTimeout = Duration(seconds: 45);

/// What a wireless device does: scan, connect, disconnect, forget; and what
/// came of the last request.
@Riverpod(keepAlive: true)
class WifiManager extends _$WifiManager {
  @override
  WifiManagerState build(String address) {
    return WifiManagerState(isScanning: false);
  }

  NetworkManagerDevice get _device =>
      ref.read(nmDevicesProvider.notifier).getDevice(address)!;

  Future<NetworkManagerClient> get _client => ref.read(nmClientProvider.future);

  /// Asks for a scan, waiting for its results; NetworkManager refuses one
  /// too soon after the last, the list then keeping the previous results.
  Future<void> scan() async {
    if (state.isScanning) return;
    final wireless = _device.wireless!;
    final lastScan = wireless.propertiesChanged
        .firstWhere((properties) => properties.contains('LastScan'))
        .timeout(_scanTimeout);
    state = state.copyWith(isScanning: true);
    try {
      await wireless.requestScan();
      await lastScan;
    } on Object {
      // Refused or timed out: the networks already listed stay.
      unawaited(lastScan.then((_) {}, onError: (_) {}));
    } finally {
      state = state.copyWith(isScanning: false);
    }
  }

  /// Connects to [network]: through its saved profile, saving [password]
  /// in it first when given; or joining it, saving a new profile (deleted
  /// again when joining fails, so that it can be tried again).
  ///
  /// Whether the device ends up on the network.
  Future<bool> connect(NmWifiNetwork network, String? password) async {
    if (state.connectingSsid != null) return false;
    state = state.copyWith(
      connectingSsid: network.ssid,
      failedSsid: null,
      failure: null,
    );
    final device = _device;
    NetworkManagerSettingsConnection? created;
    WifiFailure? failure;
    try {
      final client = await _client;
      final saved = network.savedConnection;
      final NetworkManagerActiveConnection active;
      if (saved != null) {
        if (password != null) {
          await saved.update(withPassword(await saved.getSettings(), password));
        }
        active = await client.activateConnection(
          device: device,
          connection: saved,
          accessPoint: network.bestAccessPoint,
        );
      } else {
        active = await client.addAndActivateConnection(
          connection: joinSettings(network.security, password),
          device: device,
          accessPoint: network.bestAccessPoint,
        );
        created = active.connection;
      }
      failure = await _outcome(device, active, sentPassword: password != null);
      if (failure != null && created != null) {
        await created.delete().catchError((_) {});
      }
    } on Object catch (error) {
      failure = wifiFailureOfError(error);
    }
    state = state.copyWith(
      connectingSsid: null,
      failedSsid: failure == null ? null : network.ssid,
      failure: failure,
    );
    return failure == null;
  }

  /// Follows [active] until it is up (`null`) or has failed.
  Future<WifiFailure?> _outcome(
    NetworkManagerDevice device,
    NetworkManagerActiveConnection active, {
    required bool sentPassword,
  }) async {
    final outcome = Completer<WifiFailure?>();
    // The reason the device failed with: it moves on to "disconnected"
    // right after, and the reason with it.
    NetworkManagerDeviceStateReason? reason;
    void check() {
      if (outcome.isCompleted) return;
      final deviceState = device.stateReason;
      if (deviceState.state == NetworkManagerDeviceState.failed) {
        reason = deviceState.reason;
      }
      if (active.state == NetworkManagerActiveConnectionState.activated) {
        outcome.complete(null);
      } else if (reason != null ||
          active.state == NetworkManagerActiveConnectionState.deactivated) {
        outcome.complete(
          wifiFailureOf(
            reason ?? NetworkManagerDeviceStateReason.unknown,
            sentPassword: sentPassword,
          ),
        );
      }
    }

    final subscriptions = [
      active.propertiesChanged.listen((_) => check()),
      device.propertiesChanged.listen((_) => check()),
    ];
    check();
    try {
      return await outcome.future.timeout(
        _connectTimeout,
        onTimeout: () async {
          await (await _client).deactivateConnection(active).catchError((_) {});
          return WifiFailure.failed;
        },
      );
    } finally {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    }
  }

  /// Leaves the network the device is on, until it is connected again.
  Future<void> disconnect(NmWifiNetwork network) =>
      _attempt(network, _device.disconnect);

  /// Deletes a network's saved profile (disconnecting from it).
  Future<void> forget(NmWifiNetwork network) async {
    final saved = network.savedConnection;
    if (saved != null) await _attempt(network, saved.delete);
  }

  /// Runs [request] on [network], saying so when it fails.
  Future<void> _attempt(
    NmWifiNetwork network,
    Future<void> Function() request,
  ) async {
    state = state.copyWith(failedSsid: null, failure: null);
    try {
      await request();
    } on Object catch (error) {
      state = state.copyWith(
        failedSsid: network.ssid,
        failure: wifiFailureOfError(
          error,
          otherwise: WifiFailure.requestFailed,
        ),
      );
    }
  }
}
