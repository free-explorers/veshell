import 'dart:async';

import 'package:bluez/bluez.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:upower/upower.dart';

/// A peripheral's or the machine's battery.
class FakeBattery extends Fake implements UPowerDevice {
  FakeBattery(
    this.model, {
    this.serial = '',
    this.nativePath = '/sys/battery',
    this.percentage = 50,
    this.type = UPowerDeviceType.mouse,
    this.state = UPowerDeviceState.discharging,
    this.timeToEmpty = 0,
    this.timeToFull = 0,
    this.energyRate = 0,
  });

  @override
  final String model;
  @override
  final String serial;
  @override
  final String nativePath;
  @override
  final double percentage;
  @override
  final UPowerDeviceType type;
  @override
  final UPowerDeviceState state;
  @override
  final int timeToEmpty;
  @override
  final int timeToFull;
  @override
  final double energyRate;
  @override
  Stream<List<String>> get propertiesChanged => const Stream.empty();
}

class FakeBluetoothDevice extends Fake implements BlueZDevice {
  FakeBluetoothDevice(
    this.name, {
    this.address = '00:00:00:00:00:01',
    this.connected = false,
    this.paired = false,
    String? alias,
  }) : alias = alias ?? name;

  @override
  final String name;
  @override
  final String alias;
  @override
  final String address;
  @override
  final String icon = 'audio-headset';
  @override
  bool connected;
  @override
  bool paired;

  /// The calls made, in order.
  final calls = <String>[];

  /// What [pair] and [connect] run.
  Future<void> Function()? onPair;
  Future<void> Function()? onConnect;

  @override
  Future<void> pair() async {
    calls.add('pair');
    await onPair?.call();
    paired = true;
  }

  @override
  Future<void> connect() async {
    calls.add('connect');
    await onConnect?.call();
    connected = true;
  }

  @override
  Future<void> disconnect() async {
    calls.add('disconnect');
    connected = false;
  }

  @override
  Future<void> cancelPairing() async => calls.add('cancelPairing');

  @override
  Future<void> setTrusted(bool value) async => calls.add('trusted $value');
}

class FakeAdapter extends Fake implements BlueZAdapter {
  final calls = <String>[];

  @override
  bool powered = true;
  @override
  Future<void> startDiscovery() async => calls.add('start');
  @override
  Future<void> stopDiscovery() async => calls.add('stop');
}

class FakeBluezClient extends Fake implements BlueZClient {
  BlueZAgent? agent;
  final adapter = FakeAdapter();

  @override
  List<BlueZAdapter> get adapters => [adapter];

  @override
  Future<void> registerAgent(
    BlueZAgent agent, {
    DBusObjectPath? path,
    dynamic capability = BlueZAgentCapability.keyboardDisplay,
  }) async => this.agent = agent;
}
