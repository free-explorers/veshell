import 'dart:convert';

import 'package:dbus/dbus.dart';

/// A drive, as UDisks describes it.
class UdisksDrive {
  const UdisksDrive({
    this.model = '',
    this.isEjectable = false,
    this.canPowerOff = false,
  });

  final String model;

  /// Whether its medium can be taken out.
  final bool isEjectable;

  /// Whether it can be turned off before it is unplugged.
  final bool canPowerOff;

  bool get isRemovable => isEjectable || canPowerOff;
}

/// A disk, a partition or what is stacked on one, as UDisks describes it.
class UdisksBlock {
  const UdisksBlock({
    required this.path,
    required this.device,
    this.preferredDevice = '',
    this.drive,
    this.backing,
    this.uuid = '',
    this.label = '',
    this.hintName = '',
    this.type = '',
    this.size = 0,
    this.isFilesystem = false,
    this.isEncrypted = false,
    this.isUnlocked = false,
    this.isIgnored = false,
    this.isSystem = false,
    this.mountPoints = const [],
  });

  /// Its object.
  final String path;

  /// Its device file (`/dev/dm-0`), and the one to show (`/dev/mapper/home`).
  final String device;
  final String preferredDevice;

  /// Its drive's object, when it has one of its own.
  final String? drive;

  /// The object of the encrypted block it is the contents of.
  final String? backing;
  final String uuid;
  final String label;
  final String hintName;

  /// The filesystem, e.g. `ext4`.
  final String type;
  final int size;

  /// Whether it holds a filesystem, rather than a partition table, a swap,
  /// or a member of something else.
  final bool isFilesystem;
  final bool isEncrypted;

  /// Whether its encrypted contents are open.
  final bool isUnlocked;

  /// Not for the user to see (EFI and recovery partitions).
  final bool isIgnored;

  /// Part of the machine, rather than plugged into it.
  final bool isSystem;
  final List<String> mountPoints;
}

/// What UDisks knows of the machine's disks.
class UdisksObjects {
  const UdisksObjects({this.blocks = const [], this.drives = const {}});

  /// Reads UDisks' managed objects. A property that is missing or malformed
  /// reads as empty.
  factory UdisksObjects.fromManaged(
    Map<DBusObjectPath, Map<String, Map<String, DBusValue>>> objects,
  ) {
    const prefix = 'org.freedesktop.UDisks2';
    final blocks = <UdisksBlock>[];
    final drives = <String, UdisksDrive>{};
    for (final MapEntry(key: path, value: interfaces) in objects.entries) {
      final drive = interfaces['$prefix.Drive'];
      if (drive != null) {
        drives[path.value] = UdisksDrive(
          model: _text(drive['Model']).trim(),
          isEjectable: _flag(drive['Ejectable']),
          canPowerOff: _flag(drive['CanPowerOff']),
        );
      }
      final block = interfaces['$prefix.Block'];
      if (block == null) continue;
      final filesystem = interfaces['$prefix.Filesystem'];
      final encrypted = interfaces['$prefix.Encrypted'];
      blocks.add(
        UdisksBlock(
          path: path.value,
          device: _bytes(block['Device']),
          preferredDevice: _bytes(block['PreferredDevice']),
          drive: _object(block['Drive']),
          backing: _object(block['CryptoBackingDevice']),
          uuid: _text(block['IdUUID']),
          label: _text(block['IdLabel']),
          hintName: _text(block['HintName']),
          type: _text(block['IdType']),
          size: switch (block['Size']) {
            DBusUint64(:final value) => value,
            _ => 0,
          },
          isFilesystem:
              filesystem != null && _text(block['IdUsage']) == 'filesystem',
          isEncrypted: encrypted != null,
          isUnlocked: _object(encrypted?['CleartextDevice']) != null,
          isIgnored: _flag(block['HintIgnore']),
          isSystem: _flag(block['HintSystem']),
          mountPoints: switch (filesystem?['MountPoints']) {
            final DBusArray points => [
              for (final point in points.children) _bytes(point),
            ],
            _ => const [],
          },
        ),
      );
    }
    return UdisksObjects(blocks: blocks, drives: drives);
  }

  final List<UdisksBlock> blocks;

  /// By object.
  final Map<String, UdisksDrive> drives;

  /// The object of the drive [block] is on, through what it is stacked on.
  String? driveOf(UdisksBlock block) {
    UdisksBlock? current = block;
    // Encrypted blocks nest a few levels at most.
    for (var depth = 0; current != null && depth < 8; depth++) {
      if (current.drive != null) return current.drive;
      final backing = current.backing;
      current = backing == null
          ? null
          : blocks.where((block) => block.path == backing).firstOrNull;
    }
    return null;
  }

  /// The blocks on the drive object [drive].
  Iterable<UdisksBlock> blocksOf(String drive) =>
      blocks.where((block) => driveOf(block) == drive);

  static String _text(DBusValue? value) =>
      value is DBusString ? value.value : '';

  static bool _flag(DBusValue? value) => value is DBusBoolean && value.value;

  static String? _object(DBusValue? value) =>
      value is DBusObjectPath && value.value != '/' ? value.value : null;

  /// A path: bytes ended by a zero.
  static String _bytes(DBusValue? value) =>
      value is DBusArray && value.childSignature == DBusSignature('y')
      ? utf8.decode(
          value.asByteArray().takeWhile((byte) => byte != 0).toList(),
          allowMalformed: true,
        )
      : '';
}
