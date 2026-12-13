import 'dart:async';
import 'dart:io';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/files_places.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/udisks.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volumes.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The places menu, beside the up button: the home and the user's folders,
/// the bookmarks, the volumes (an unmounted one is mounted on the way), and
/// the trash.
class FilesPlacesMenu extends HookWidget {
  const FilesPlacesMenu({
    required this.onGoTo,
    required this.density,
    super.key,
  });

  final ValueChanged<String> onGoTo;
  final VisualDensity density;

  @override
  Widget build(BuildContext context) {
    // The first place takes the focus when the menu opens, so the keyboard
    // walks the menu and Escape closes it.
    final firstPlace = useFocusNode(debugLabel: 'files-places-first');
    return MenuAnchor(
      // Read when the menu opens, not while the tile shows.
      menuChildren: [_PlaceItems(onGoTo: onGoTo, firstFocus: firstPlace)],
      builder: (context, controller, _) => IconButton(
        visualDensity: density,
        tooltip: context.l10n.places,
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        icon: const ShellIcon(MdiIcons.bookmarkMultipleOutline),
      ),
    );
  }
}

class _PlaceItems extends HookConsumerWidget {
  const _PlaceItems({required this.onGoTo, required this.firstFocus});

  final ValueChanged<String> onGoTo;
  final FocusNode firstFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final places = ref.watch(filesPlacesProvider).value ?? const [];
    // The items are built when the menu opens, maybe before the places are
    // read: focus the first one once it is there.
    useEffect(() {
      if (places.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (firstFocus.context != null) {
            firstFocus.requestFocus();
          }
        });
      }
      return null;
    }, [places.isNotEmpty]);
    final volumes = [
      for (final volume in ref.watch(volumesProvider))
        if (_listed(volume)) volume,
    ];
    final folders = [
      for (final place in places)
        if (place.kind != FilesPlaceKind.bookmark &&
            place.kind != FilesPlaceKind.trash &&
            place.kind != FilesPlaceKind.root &&
            place.kind != FilesPlaceKind.volume &&
            place.kind != FilesPlaceKind.removable)
          place,
    ];
    final bookmarks = [
      for (final place in places)
        if (place.kind == FilesPlaceKind.bookmark) place,
    ];
    final trash = [
      for (final place in places)
        if (place.kind == FilesPlaceKind.trash) place,
    ];

    Widget placeItem(FilesPlace place) => MenuItemButton(
      focusNode: identical(place, places.firstOrNull) ? firstFocus : null,
      leadingIcon: ShellIcon(_iconOf(place.kind)),
      onPressed: () => onGoTo(place.path),
      child: Text(switch (place.kind) {
        FilesPlaceKind.home => l10n.home,
        FilesPlaceKind.trash => l10n.trash,
        _ => place.name,
      }),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...folders.map(placeItem),
        if (bookmarks.isNotEmpty) const Divider(),
        ...bookmarks.map(placeItem),
        if (volumes.isNotEmpty) const Divider(),
        for (final volume in volumes)
          MenuItemButton(
            leadingIcon: ShellIcon(
              volume.isRemovable ? MdiIcons.usbFlashDrive : MdiIcons.harddisk,
            ),
            onPressed: () => unawaited(_openVolume(ref, volume)),
            child: Text(volume.name),
          ),
        const Divider(),
        ...trash.map(placeItem),
      ],
    );
  }

  /// The volumes a user keeps files on: removable or mounted for the user,
  /// and those UDisks can mount; not the system's own.
  static bool _listed(Volume volume) {
    final mountPoint = volume.mountPoint;
    if (mountPoint == null) {
      return volume.action == VolumeAction.mount && volume.block != null;
    }
    return volume.isRemovable || isUserMount(mountPoint);
  }

  Future<void> _openVolume(WidgetRef ref, Volume volume) async {
    var mountPoint = volume.mountPoint;
    final block = volume.block;
    if (mountPoint == null && block != null) {
      try {
        await ref.read(udisksServiceProvider).mount(block);
        final mounts = parseMounts(
          await File('/proc/self/mountinfo').readAsString(),
        );
        for (final mount in mounts) {
          if (mount.source == volume.device) {
            mountPoint = mount.path;
          }
        }
      } on Object catch (error) {
        platformLog.warning('Could not mount ${volume.device}: $error');
      }
    }
    if (mountPoint != null) {
      onGoTo(mountPoint);
    }
  }

  static IconData _iconOf(FilesPlaceKind kind) => switch (kind) {
    FilesPlaceKind.root => MdiIcons.harddisk,
    FilesPlaceKind.volume => MdiIcons.harddisk,
    FilesPlaceKind.removable => MdiIcons.usbFlashDrive,
    FilesPlaceKind.home => MdiIcons.home,
    FilesPlaceKind.desktop => MdiIcons.monitor,
    FilesPlaceKind.documents => MdiIcons.fileDocumentOutline,
    FilesPlaceKind.download => MdiIcons.download,
    FilesPlaceKind.music => MdiIcons.musicNote,
    FilesPlaceKind.pictures => MdiIcons.imageOutline,
    FilesPlaceKind.videos => MdiIcons.videoOutline,
    FilesPlaceKind.templates => MdiIcons.fileDocumentMultipleOutline,
    FilesPlaceKind.publicShare => MdiIcons.folderAccountOutline,
    FilesPlaceKind.bookmark => MdiIcons.bookmarkOutline,
    FilesPlaceKind.trash => MdiIcons.trashCanOutline,
  };
}
