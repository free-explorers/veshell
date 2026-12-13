import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/files_places.dart';
import 'package:shell/file_explorer/widget/file_entry_icon.dart';

/// The glyph of a place, as a folder of its own kind: the home, the user's
/// folders and the bookmarks are folders; the root, the trash and the
/// volumes are what they are.
IconData filesPlaceIcon(FilesPlaceKind kind) => switch (kind) {
  FilesPlaceKind.root => MdiIcons.harddisk,
  FilesPlaceKind.home => MdiIcons.folderHome,
  FilesPlaceKind.desktop => MdiIcons.folderTable,
  FilesPlaceKind.documents => MdiIcons.folderText,
  FilesPlaceKind.download => MdiIcons.folderDownload,
  FilesPlaceKind.music => MdiIcons.folderMusic,
  FilesPlaceKind.pictures => MdiIcons.folderImage,
  FilesPlaceKind.videos => MdiIcons.folderPlay,
  FilesPlaceKind.templates => MdiIcons.folderFile,
  FilesPlaceKind.publicShare => MdiIcons.folderAccount,
  FilesPlaceKind.bookmark => MdiIcons.folderStar,
  FilesPlaceKind.trash => MdiIcons.trashCan,
  FilesPlaceKind.volume => MdiIcons.harddisk,
  FilesPlaceKind.removable => MdiIcons.usbFlashDrive,
};

/// An entry's icon in Files: its kind's, or its place's when it is one
/// (Documents, Music, the trash...), wherever it is listed.
class FilesEntryIcon extends ConsumerWidget {
  const FilesEntryIcon({
    required this.entry,
    this.size = 24,
    this.isDimmed = false,
    super.key,
  });

  final FileEntry entry;
  final double size;
  final bool isDimmed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final path = entry.path.path;
    final kind = entry.isDirectory
        ? ref.watch(filesPlaceKindsProvider.select((kinds) => kinds[path])) ??
              _pseudoKind(ref, path)
        : null;
    return FileKindIcon(
      kind: entry.kind,
      size: size,
      isDimmed: isDimmed,
      icon: kind == null ? null : filesPlaceIcon(kind),
    );
  }

  /// The roots listed under a label rather than as found (`/`, the volumes
  /// UDisks can mount).
  static FilesPlaceKind? _pseudoKind(WidgetRef ref, String path) {
    if (path == '/') {
      return FilesPlaceKind.root;
    }
    if (!path.startsWith(filesVolumePrefix)) {
      return null;
    }
    // Only listed on the Places level, which watches the same list.
    return ref.watch(
      filesPlacesLevelProvider.select(
        (places) =>
            places.where((place) => place.path == path).firstOrNull?.kind,
      ),
    );
  }
}
