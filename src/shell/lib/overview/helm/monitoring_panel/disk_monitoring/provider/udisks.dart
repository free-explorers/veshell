import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/udisks_objects.dart';
import 'package:shell/shared/provider/dbus_client.dart';

part 'udisks.g.dart';

/// Injectable boundary: tests never touch the machine's disks.
abstract class UdisksService {
  Stream<void> get changes;
  Future<UdisksObjects> read();
  Future<void> mount(String block);
  Future<void> unmount(String block);

  /// Unmounts everything on [drive], then lets its medium go, or turns it
  /// off.
  Future<void> eject(String drive);
}

class Udisks2 implements UdisksService {
  Udisks2(this._client)
    : _manager = DBusRemoteObjectManager(
        _client,
        name: _name,
        path: DBusObjectPath('/org/freedesktop/UDisks2'),
      );

  static const _name = 'org.freedesktop.UDisks2';
  final DBusClient _client;
  final DBusRemoteObjectManager _manager;

  @override
  Stream<void> get changes => _manager.signals.map((_) {});

  @override
  Future<UdisksObjects> read() async =>
      UdisksObjects.fromManaged(await _manager.getManagedObjects());

  @override
  Future<void> mount(String block) => _call(block, 'Filesystem', 'Mount');

  @override
  Future<void> unmount(String block) => _call(block, 'Filesystem', 'Unmount');

  @override
  Future<void> eject(String drive) async {
    final objects = await read();
    final blocks = objects.blocksOf(drive).toList();
    for (final block in blocks) {
      // One call per place it is mounted at.
      for (final _ in block.mountPoints) {
        await unmount(block.path);
      }
    }
    for (final block in blocks) {
      if (block.isEncrypted && block.isUnlocked) {
        await _call(block.path, 'Encrypted', 'Lock');
      }
    }
    final properties = objects.drives[drive];
    if (properties?.isEjectable ?? false) {
      await _call(drive, 'Drive', 'Eject');
    } else if (properties?.canPowerOff ?? false) {
      await _call(drive, 'Drive', 'PowerOff');
    }
  }

  /// Calls a method taking options only. May ask for authorization.
  Future<void> _call(String path, String interface, String method) =>
      DBusRemoteObject(
        _client,
        name: _name,
        path: DBusObjectPath(path),
      ).callMethod('$_name.$interface', method, [
        DBusDict.stringVariant(const {}),
      ], allowInteractiveAuthorization: true);
}

@riverpod
UdisksService udisksService(Ref ref) => Udisks2(ref.watch(dbusClientProvider));
