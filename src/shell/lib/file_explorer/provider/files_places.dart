import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/udisks.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volumes.dart';

part 'files_places.g.dart';

/// The places Files knows: the root, the home, the user's folders that
/// exist, the GTK bookmarks, the volumes mounted for the user, and the trash.
/// Read once, and again when the Places level is shown.
@riverpod
Future<List<FilesPlace>> filesPlaces(Ref ref) async {
  final environment = Platform.environment;
  final home = environment['HOME'] ?? '/';
  final configHome = switch (environment['XDG_CONFIG_HOME']) {
    final String path when path.isNotEmpty && p.isAbsolute(path) => path,
    _ => p.join(home, '.config'),
  };

  Future<String> read(String path) async {
    try {
      return await File(path).readAsString();
    } on FileSystemException {
      return '';
    }
  }

  Future<bool> isFolder(String path) async =>
      await FileSystemEntity.type(path) == FileSystemEntityType.directory;

  final userDirectories = parseUserDirectories(
    await read(p.join(configHome, 'user-dirs.dirs')),
    home: home,
  );
  final bookmarks = parseGtkBookmarks(
    await read(p.join(configHome, 'gtk-3.0', 'bookmarks')),
  );
  final mounts = parseMounts(await read('/proc/self/mountinfo'));
  return [
    const FilesPlace(path: '/', name: '/', kind: FilesPlaceKind.root),
    FilesPlace(path: home, name: p.basename(home), kind: FilesPlaceKind.home),
    for (final place in userDirectories)
      if (await isFolder(place.path)) place,
    for (final place in bookmarks)
      if (await isFolder(place.path)) place,
    for (final mount in mounts)
      if (isUserMount(mount.path))
        FilesPlace(
          path: mount.path,
          name: p.basename(mount.path),
          kind: FilesPlaceKind.volume,
        ),
    FilesPlace(
      path: p.join(FileOperationEnvironment.current().homeTrash, 'files'),
      name: '',
      kind: FilesPlaceKind.trash,
    ),
  ];
}

/// The roots of the Places level, in its order: `/`, the home, the trash,
/// then the places outside the home (bookmarks, volumes). Going up from one
/// of them leads to the Places level.
@riverpod
List<FilesPlace> filesRoots(Ref ref) {
  final l10n = ref.watch(shellLocalizationsProvider);
  final home = Platform.environment['HOME'] ?? '/';
  final places =
      ref.watch(filesPlacesProvider).value ??
      [
        FilesPlace(
          path: p.join(FileOperationEnvironment.current().homeTrash, 'files'),
          name: '',
          kind: FilesPlaceKind.trash,
        ),
      ];
  return filesRootsOf(
    places,
    home: home,
    homeLabel: l10n.home,
    trashLabel: l10n.trash,
  );
}

/// The kind of each place, by path: what a folder's icon says, wherever it
/// is listed.
@riverpod
Map<String, FilesPlaceKind> filesPlaceKinds(Ref ref) => {
  for (final place
      in ref.watch(filesPlacesProvider).value ?? const <FilesPlace>[])
    place.path: place.kind,
};

/// The entries of the Places level: the roots, then the volumes UDisks can
/// mount. Watching it watches the volumes, so it is only listed while shown.
@riverpod
List<FilesPlace> filesPlacesLevel(Ref ref) {
  final roots = ref.watch(filesRootsProvider);
  final home = Platform.environment['HOME'] ?? '/';
  final listed = {for (final root in roots) root.path};
  return [
    ...roots,
    for (final volume in ref.watch(volumesProvider))
      if (_placeOfVolume(volume, home: home) case final place?
          when !listed.contains(place.path))
        place,
  ];
}

FilesPlace? _placeOfVolume(Volume volume, {required String home}) {
  final kind = volume.isRemovable
      ? FilesPlaceKind.removable
      : FilesPlaceKind.volume;
  final mountPoint = volume.mountPoint;
  if (mountPoint == null) {
    if (volume.action != VolumeAction.mount || volume.block == null) {
      return null;
    }
    return FilesPlace(
      path: '$filesVolumePrefix${volume.device}',
      name: volume.name,
      kind: kind,
    );
  }
  if (!volume.isRemovable && !isUserMount(mountPoint)) {
    return null;
  }
  if (mountPoint == '/' ||
      p.equals(mountPoint, home) ||
      p.isWithin(home, mountPoint)) {
    return null;
  }
  return FilesPlace(path: mountPoint, name: volume.name, kind: kind);
}

/// The roots of the Places level among [places]: `/`, the home, the trash,
/// then the bookmarks and volumes outside [home], labelled for the list.
List<FilesPlace> filesRootsOf(
  List<FilesPlace> places, {
  required String home,
  required String homeLabel,
  required String trashLabel,
}) {
  bool outsideHome(String path) =>
      path != '/' && !p.equals(path, home) && !p.isWithin(home, path);
  final trash = places.where((place) => place.kind == FilesPlaceKind.trash);
  final roots = [
    const FilesPlace(path: '/', name: '/', kind: FilesPlaceKind.root),
    FilesPlace(path: home, name: homeLabel, kind: FilesPlaceKind.home),
    for (final place in trash)
      FilesPlace(path: place.path, name: trashLabel, kind: place.kind),
    for (final place in places)
      if ((place.kind == FilesPlaceKind.bookmark ||
              place.kind == FilesPlaceKind.volume ||
              place.kind == FilesPlaceKind.removable) &&
          outsideHome(place.path))
        place,
  ];
  final seen = <String>{};
  return [
    for (final root in roots)
      if (seen.add(root.path)) root,
  ];
}

/// Mounts the volume of [device] among [volumes] with [udisks] and answers
/// its mount point, or null when it could not be mounted.
Future<String?> filesMountVolume(
  List<Volume> volumes,
  UdisksService udisks,
  String device,
) async {
  final volume = volumes.where((volume) => volume.device == device).firstOrNull;
  if (volume == null) {
    return null;
  }
  if (volume.mountPoint case final mountPoint?) {
    return mountPoint;
  }
  final block = volume.block;
  if (block == null) {
    return null;
  }
  await udisks.mount(block);
  final mounts = parseMounts(await File('/proc/self/mountinfo').readAsString());
  for (final mount in mounts) {
    if (mount.source == volume.device) {
      return mount.path;
    }
  }
  return null;
}
