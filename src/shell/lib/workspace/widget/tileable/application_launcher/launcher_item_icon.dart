import 'dart:io';

import 'package:collection/collection.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/browser_app/widget/browser_site_icon.dart';
import 'package:shell/browser_app/widget/search_engine_icon.dart';
import 'package:shell/file_explorer/model/file_kind.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/files_places.dart';
import 'package:shell/file_explorer/widget/file_entry_icon.dart';
import 'package:shell/files_app/widget/files_entry_icon.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The icon of [item], filling its square box: an application's own, a
/// site's, a folder's as Files draws it, a search engine's.
class LauncherItemIcon extends StatelessWidget {
  const LauncherItemIcon({required this.item, super.key});

  final LauncherItem item;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest.shortestSide;
      return switch (item) {
        LauncherApplication(:final entry, :final name) => AppIconByPath(
          path: entry.entries[DesktopEntryKey.icon.string],
          title: name,
        ),
        LauncherSite(:final icon, :final favicon) => _SiteIcon(
          icon: icon,
          favicon: favicon,
          size: size,
        ),
        LauncherPage(:final page) => _SiteIcon(
          icon: page.icon,
          favicon: page.favicon,
          size: size,
        ),
        LauncherAddress() => _SiteIcon(icon: '', favicon: '', size: size),
        LauncherFolder(:final place) => _FolderIcon(
          path: place.path,
          size: size,
        ),
        LauncherWebSearch(:final engine) => SearchEngineIcon(
          engine: engine,
          size: size,
        ),
      };
    },
  );
}

/// A site's icon; the globe, on a plate as large as an icon, without one.
class _SiteIcon extends StatelessWidget {
  const _SiteIcon({
    required this.icon,
    required this.favicon,
    required this.size,
  });

  final String icon;
  final String favicon;
  final double size;

  static bool _exists(String path) =>
      path.isNotEmpty && File(path).existsSync();

  @override
  Widget build(BuildContext context) {
    if (_exists(icon) || _exists(favicon)) {
      return BrowserSiteIcon(icon: icon, favicon: favicon, size: size);
    }
    final colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(size * 0.22),
      ),
      child: Center(
        child: ShellIcon(
          MdiIcons.web,
          size: size * 0.55,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// A folder, of its own kind when it is one of the user's (Music,
/// Downloads).
class _FolderIcon extends ConsumerWidget {
  const _FolderIcon({required this.path, required this.size});

  final String path;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Bookmarked, it is also in the places as such: only its other kind says
    // something here.
    final kind = ref.watch(
      filesPlacesProvider.select(
        (places) => places.value
            ?.firstWhereOrNull(
              (place) =>
                  place.path == path && place.kind != FilesPlaceKind.bookmark,
            )
            ?.kind,
      ),
    );
    return FileKindIcon(
      kind: FileKind.folder,
      icon: kind == null ? null : filesPlaceIcon(kind),
      size: size,
    );
  }
}
