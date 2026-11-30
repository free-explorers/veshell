import 'dart:async';

import 'package:bluez/bluez.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/control_panel/bluetooth/model/bluetooth_request.dart';
import 'package:shell/shared/bluez/provider/bluez_client.dart';

part 'bluetooth_requests.g.dart';

/// The requests made of the Bluetooth devices, by address: the one going on,
/// or the last one when it failed. Kept apart from BlueZ's own properties,
/// which change many times a second while searching.
///
/// Answers BlueZ's pairing questions (its agent) while it is watched, for
/// the devices the user is pairing here only.
@riverpod
class BluetoothRequests extends _$BluetoothRequests {
  /// The answer the pairing waits for, and the device it is for.
  ({String address, Completer<String?> answer})? _question;

  /// The devices whose pairing the user cancelled.
  final _cancelled = <String>{};

  @override
  IMap<String, BluetoothRequest> build() {
    ref
      ..listen(bluezClientProvider, (_, next) {
        final client = next.value;
        if (client != null) unawaited(_registerAgent(client));
      }, fireImmediately: true)
      ..onDispose(() => _answer(null));
    return const IMapConst({});
  }

  Future<void> _registerAgent(BlueZClient client) async {
    try {
      await client.registerAgent(_PairingAgent(this));
    } on Object catch (_) {
      // Refused (an isolated instance), or BlueZ has no agent manager: only
      // devices that ask nothing can be paired.
    }
  }

  Future<bool> connect(BlueZDevice device) => _run(
    device.address,
    BluetoothActivity.connecting,
    device.connect,
    done: (error) => error is BlueZAlreadyConnectedException,
  );

  Future<bool> disconnect(BlueZDevice device) => _run(
    device.address,
    BluetoothActivity.disconnecting,
    device.disconnect,
    done: (error) => error is BlueZNotConnectedException,
  );

  /// Removes the device's pairing.
  Future<bool> forget(BlueZDevice device) =>
      _run(device.address, null, () => device.adapter.removeDevice(device));

  /// Pairs with the device, then connects to it; only a pairing that
  /// succeeded is trusted, so that the device may reconnect by itself.
  /// Whether it is paired: connecting may have failed after that.
  Future<bool> pair(BlueZDevice device) async {
    final address = device.address;
    _cancelled.remove(address);
    final isPaired = await _run(
      address,
      BluetoothActivity.pairing,
      device.pair,
      done: (error) => error is BlueZAlreadyExistsException,
    );
    if (!isPaired) return false;
    try {
      await device.setTrusted(true);
    } on Object catch (_) {}
    if (ref.mounted) await connect(device);
    return true;
  }

  Future<void> cancelPairing(BlueZDevice device) async {
    _cancelled.add(device.address);
    if (_question?.address == device.address) _answer(null);
    try {
      await device.cancelPairing();
    } on Object catch (_) {}
  }

  /// Answers what the device's pairing asks: its code, or the confirmed one.
  void answer(String address, String code) {
    if (_question?.address == address) _answer(code);
  }

  /// Runs [request], showing [activity] meanwhile and how it failed after. An
  /// error [done] tells apart means there was nothing left to do.
  Future<bool> _run(
    String address,
    BluetoothActivity? activity,
    Future<void> Function() request, {
    bool Function(Object error)? done,
  }) async {
    if (state[address]?.isBusy ?? false) return false;
    _set(address, BluetoothRequest(activity: activity));
    BluetoothFailure? failure;
    var succeeded = true;
    try {
      await request();
    } on Object catch (error) {
      if (!(done?.call(error) ?? false)) {
        succeeded = false;
        final isCancelled =
            activity == BluetoothActivity.pairing && _cancelled.remove(address);
        failure = isCancelled ? null : bluetoothFailure(error, activity);
      }
    }
    if (ref.mounted) {
      _set(
        address,
        failure == null ? null : BluetoothRequest(failure: failure),
      );
    }
    return succeeded;
  }

  void _set(String address, BluetoothRequest? request) => state =
      request == null ? state.remove(address) : state.add(address, request);

  /// Whether the user is pairing the device here.
  bool _isPairing(String address) =>
      ref.mounted && state[address]?.activity == BluetoothActivity.pairing;

  void _prompt(String address, PairingPrompt? prompt) {
    if (!_isPairing(address)) return;
    _set(
      address,
      BluetoothRequest(activity: BluetoothActivity.pairing, prompt: prompt),
    );
  }

  /// Asks the user; `null` when they refuse, or the pairing is over.
  Future<String?> _ask(String address, PairingPrompt prompt) async {
    if (!_isPairing(address) || _cancelled.contains(address)) return null;
    _answer(null);
    final completer = Completer<String?>();
    _question = (address: address, answer: completer);
    _prompt(address, prompt);
    final answer = await completer.future;
    // Read by the bus's handler, after which the pairing goes on.
    if (ref.mounted) _prompt(address, null);
    return answer;
  }

  void _answer(String? code) {
    final question = _question;
    _question = null;
    question?.answer.complete(code);
  }

  /// BlueZ ended the pairing under way: nothing is asked any more.
  void _clearPrompts() {
    _answer(null);
    if (!ref.mounted) return;
    for (final MapEntry(key: address, value: request) in state.entries) {
      if (request.prompt != null) _prompt(address, null);
    }
  }
}

/// Puts BlueZ's questions to the user, through [_requests].
class _PairingAgent extends BlueZAgent {
  _PairingAgent(this._requests);

  final BluetoothRequests _requests;

  static String _passkey(int passkey) => '$passkey'.padLeft(6, '0');

  @override
  Future<BlueZAgentPinCodeResponse> requestPinCode(BlueZDevice device) async {
    final code = await _requests._ask(
      device.address,
      const PairingCodeEntry(isPasskey: false),
    );
    return code == null
        ? BlueZAgentPinCodeResponse.rejected()
        : BlueZAgentPinCodeResponse.success(code);
  }

  @override
  Future<BlueZAgentPasskeyResponse> requestPasskey(BlueZDevice device) async {
    final code = await _requests._ask(
      device.address,
      const PairingCodeEntry(isPasskey: true),
    );
    final passkey = code == null ? null : int.tryParse(code);
    return passkey == null
        ? BlueZAgentPasskeyResponse.rejected()
        : BlueZAgentPasskeyResponse.success(passkey);
  }

  @override
  Future<BlueZAgentResponse> displayPinCode(
    BlueZDevice device,
    String pinCode,
  ) async {
    if (!_requests._isPairing(device.address)) {
      return BlueZAgentResponse.rejected();
    }
    _requests._prompt(device.address, PairingCodeDisplay(pinCode));
    return BlueZAgentResponse.success();
  }

  @override
  Future<void> displayPasskey(
    BlueZDevice device,
    int passkey,
    int entered,
  ) async =>
      _requests._prompt(device.address, PairingCodeDisplay(_passkey(passkey)));

  @override
  Future<BlueZAgentResponse> requestConfirmation(
    BlueZDevice device,
    int passkey,
  ) async {
    final answer = await _requests._ask(
      device.address,
      PairingConfirmation(_passkey(passkey)),
    );
    return answer == null
        ? BlueZAgentResponse.rejected()
        : BlueZAgentResponse.success();
  }

  /// A pairing without a code: the user just asked for it.
  @override
  Future<BlueZAgentResponse> requestAuthorization(BlueZDevice device) async =>
      _requests._isPairing(device.address)
      ? BlueZAgentResponse.success()
      : BlueZAgentResponse.rejected();

  /// A service of a device that is not trusted, paired before or elsewhere.
  @override
  Future<BlueZAgentResponse> authorizeService(
    BlueZDevice device,
    BlueZUUID uuid,
  ) async => device.paired || _requests._isPairing(device.address)
      ? BlueZAgentResponse.success()
      : BlueZAgentResponse.rejected();

  @override
  Future<void> cancel() async => _requests._clearPrompts();

  @override
  Future<void> release() async => _requests._clearPrompts();
}
