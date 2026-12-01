import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/udisks_objects.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/space.dart';

/// What can be done with a volume, besides opening it.
enum VolumeAction { mount, unmount, eject }

/// A filesystem the user can keep files on, mounted or not.
@immutable
class Volume {
  const Volume({
    required this.id,
    required this.device,
    this.mountPoint,
    this.label = '',
    this.model = '',
    this.type = '',
    this.size = 0,
    this.space,
    this.action,
    this.block,
    this.drive,
    this.isRemovable = false,
  });

  /// Identifies it among the others, across being mounted.
  final String id;
  final String device;

  /// `null` when it is not mounted.
  final String? mountPoint;
  final String label;

  /// Its drive's.
  final String model;
  final String type;

  /// What it can hold, in bytes; 0 when only [space] says.
  final int size;

  /// `null` when it is not mounted, or could not be read.
  final DiskSpace? space;
  final VolumeAction? action;

  /// Its UDisks object, and its drive's.
  final String? block;
  final String? drive;
  final bool isRemovable;

  bool get isMounted => mountPoint != null;

  /// What it is called, apart from the system's own (`/`): its label, or
  /// where it is mounted when that tells, or its drive.
  String get name {
    if (label.isNotEmpty) return label;
    final mountPoint = this.mountPoint;
    if (mountPoint != null && !isUserMount(mountPoint)) {
      return mountPoint
          .split('/')
          .lastWhere((part) => part.isNotEmpty, orElse: () => '/');
    }
    return model.isNotEmpty ? model : device.split('/').last;
  }

  Volume withSpace(DiskSpace? space) => Volume(
    id: id,
    device: device,
    mountPoint: mountPoint,
    label: label,
    model: model,
    type: type,
    size: size,
    space: space,
    action: action,
    block: block,
    drive: drive,
    isRemovable: isRemovable,
  );
}

/// Whether [mountPoint] is where a user's own mounts go.
bool isUserMount(String mountPoint) =>
    mountPoint.startsWith('/run/media/') || mountPoint.startsWith('/media/');

/// A mounted filesystem backed by a device.
typedef Mount = ({String path, String source, String type});

/// The filesystems of `/proc/self/mountinfo` ([contents]) backed by a device,
/// but loop devices (an image's contents, snaps) and the boot loader's.
List<Mount> parseMounts(String contents) => [
  for (final line in contents.split('\n'))
    if (_parseMount(line) case final mount?
        when mount.source.startsWith('/dev/') &&
            !mount.source.startsWith('/dev/loop') &&
            !_isBoot(mount.path))
      mount,
];

Mount? _parseMount(String line) {
  // Id, parent, device, root, path, options, optional fields, a dash; then
  // the type and the source.
  final fields = line.split(' ');
  final dash = fields.indexOf('-', 6);
  if (dash < 0 || fields.length < dash + 3) return null;
  return (
    path: unescapeMountField(fields[4]),
    source: unescapeMountField(fields[dash + 2]),
    type: fields[dash + 1],
  );
}

bool _isBoot(String path) => const [
  '/boot',
  '/efi',
].any((boot) => path == boot || path.startsWith('$boot/'));

/// Undoes the kernel's escapes: `\040` for a space.
String unescapeMountField(String field) {
  if (!field.contains(r'\')) return field;
  final bytes = utf8.encode(field);
  final result = <int>[];
  for (var i = 0; i < bytes.length; i++) {
    final code = bytes[i] == 0x5c && i + 3 < bytes.length
        ? int.tryParse(
            String.fromCharCodes(bytes.sublist(i + 1, i + 4)),
            radix: 8,
          )
        : null;
    if (code == null) {
      result.add(bytes[i]);
    } else {
      result.add(code);
      i += 3;
    }
  }
  return utf8.decode(result, allowMalformed: true);
}

/// The volumes to show: the system's, the other mounted ones by path, then
/// those that are not by name.
///
/// A filesystem mounted several times (bind mounts, btrfs subvolumes) is one
/// volume, at its shortest path, and one spread over several devices too.
/// Without UDisks, only what is mounted shows, and nothing can be done with
/// it.
List<Volume> listVolumes(List<Mount> mounts, UdisksObjects objects) {
  UdisksBlock? blockOf(Mount mount) =>
      objects.blocks.firstWhereOrNull(
        (block) => block.mountPoints.contains(mount.path),
      ) ??
      objects.blocks.firstWhereOrNull(
        (block) =>
            block.device == mount.source ||
            block.preferredDevice == mount.source,
      );
  String idOf(UdisksBlock block) =>
      block.uuid.isNotEmpty ? block.uuid : block.device;

  final mounted = <String, (Mount, UdisksBlock?)>{};
  for (final mount in mounts) {
    final block = blockOf(mount);
    if (block != null && block.isIgnored) continue;
    final id = block == null ? mount.source : idOf(block);
    final known = mounted[id];
    if (known == null || mount.path.length < known.$1.path.length) {
      mounted[id] = (mount, block);
    }
  }

  final root = mounted.values
      .firstWhereOrNull((entry) => entry.$1.path == '/')
      ?.$2;
  final systemDrive = root == null ? null : objects.driveOf(root);

  Volume volume(String id, Mount? mount, UdisksBlock? block) {
    final drivePath = block == null ? null : objects.driveOf(block);
    final drive = objects.drives[drivePath];
    final isRemovable =
        block != null &&
        !block.isSystem &&
        drivePath != systemDrive &&
        (drive?.isRemovable ?? false);
    final VolumeAction? action;
    if (block == null) {
      action = null;
    } else if (mount == null) {
      action = VolumeAction.mount;
    } else if (isRemovable) {
      action = VolumeAction.eject;
    } else if (isUserMount(mount.path)) {
      action = VolumeAction.unmount;
    } else {
      action = null;
    }
    final hintName = block?.hintName ?? '';
    return Volume(
      id: id,
      device: switch (block) {
        null => mount!.source,
        UdisksBlock(preferredDevice: '') => block.device,
        _ => block.preferredDevice,
      },
      mountPoint: mount?.path,
      label: hintName.isNotEmpty ? hintName : block?.label ?? '',
      model: drive?.model ?? '',
      type: mount?.type ?? block?.type ?? '',
      size: block?.size ?? 0,
      action: action,
      block: block?.path,
      drive: isRemovable ? drivePath : null,
      isRemovable: isRemovable,
    );
  }

  final unmounted = <String, Volume>{};
  for (final block in objects.blocks) {
    final id = idOf(block);
    if (block.isFilesystem &&
        !block.isIgnored &&
        block.size > 0 &&
        block.mountPoints.isEmpty &&
        !block.device.startsWith('/dev/loop') &&
        !mounted.containsKey(id)) {
      unmounted[id] ??= volume(id, null, block);
    }
  }
  return [
    ...mounted.entries
        .map((entry) => volume(entry.key, entry.value.$1, entry.value.$2))
        .sorted((a, b) => a.mountPoint!.compareTo(b.mountPoint!)),
    ...unmounted.values.sorted(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    ),
  ];
}
