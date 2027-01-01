import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/util/normalizing_svg_file_loader.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/widget/file_explorer_view.dart';
import 'package:shell/file_preview/provider/file_preview.dart';
import 'package:shell/file_preview/widget/file_preview_view.dart';
import 'package:shell/files_app/provider/files_listing.dart';
import 'package:shell/files_app/widget/files_entry_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:vector_graphics/vector_graphics_compat.dart'
    show RenderingStrategy;

/// A thumbnail of the strip, and its place with the space after it.
const _thumbnailSize = 64.0;
const double _thumbnailExtent = _thumbnailSize + 8;
const _stripPadding = 12.0;
const _stripScrollDuration = Duration(milliseconds: 200);

/// A folder's files one at a time, each previewed as it is when selected,
/// with a strip of their thumbnails at the bottom to go through them.
///
/// It is only looked at: sub-folders are left to the columns, and nothing in
/// it selects, opens, moves or takes a drop.
class FilesFolderPreview extends HookConsumerWidget {
  const FilesFolderPreview({required this.folder, super.key});

  final FileEntry folder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = sortedEntriesOf(ref, folder.path);
    final shownPath = useState<DirectoryPath?>(null);
    final lastIndex = useRef(0);
    return entries.when(
      skipLoadingOnReload: true,
      data: (entryList) {
        if (entryList.isEmpty) {
          return const FileEmptyDirectory(isFiltered: false);
        }
        final files = [
          for (final entry in entryList)
            if (!entry.isDirectory) entry,
        ];
        if (files.isEmpty) {
          return _FolderSummary(folder: folder, count: entryList.length);
        }
        var index = files.indexWhere((file) => file.path == shownPath.value);
        if (index < 0) {
          // The file shown has gone: the one that took its place.
          index = lastIndex.value.clamp(0, files.length - 1);
        }
        lastIndex.value = index;
        void show(int index) => shownPath.value = files[index].path;
        final file = files[index];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              // One of its own per file: a player never outlives its slide.
              child: FilePreviewView(key: ValueKey(file.path), path: file.path),
            ),
            _Caption(
              name: file.name,
              index: index,
              count: files.length,
              onShow: show,
            ),
            if (files.length > 1)
              _ThumbnailStrip(files: files, index: index, onShow: show)
            else
              const SizedBox(height: 8),
          ],
        );
      },
      error: (error, _) => const SizedBox.shrink(),
      loading: () => const Center(child: CircularProgressIndicator()),
    );
  }
}

/// A folder holding only folders: there is no file to show.
class _FolderSummary extends StatelessWidget {
  const _FolderSummary({required this.folder, required this.count});

  final FileEntry folder;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilesEntryIcon(entry: folder, size: 96),
          const SizedBox(height: 12),
          Text(
            context.l10n.itemCount(count),
            style: theme.textTheme.bodyLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// The name of the file shown and its place among the others, between the
/// buttons to the previous and the next one.
class _Caption extends StatelessWidget {
  const _Caption({
    required this.name,
    required this.index,
    required this.count,
    required this.onShow,
  });

  final String name;
  final int index;
  final int count;
  final ValueChanged<int> onShow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          if (count > 1)
            IconButton(
              tooltip: context.l10n.previous,
              onPressed: index > 0 ? () => onShow(index - 1) : null,
              icon: const ShellIcon(MdiIcons.chevronLeft),
            ),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                if (count > 1) ...[
                  const SizedBox(width: 12),
                  Text(
                    '${index + 1} / $count',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (count > 1)
            IconButton(
              tooltip: context.l10n.next,
              onPressed: index < count - 1 ? () => onShow(index + 1) : null,
              icon: const ShellIcon(MdiIcons.chevronRight),
            ),
        ],
      ),
    );
  }
}

/// Every file as a thumbnail in a row, the one shown outlined and kept in
/// view. Only the thumbnails in view are made.
class _ThumbnailStrip extends HookWidget {
  const _ThumbnailStrip({
    required this.files,
    required this.index,
    required this.onShow,
  });

  final List<FileEntry> files;
  final int index;
  final ValueChanged<int> onShow;

  @override
  Widget build(BuildContext context) {
    final controller = useScrollController();
    final animate = !MediaQuery.disableAnimationsOf(context);
    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!controller.hasClients) {
          return;
        }
        final position = controller.position;
        // In the middle, as far as the ends of the strip allow.
        final target =
            (_stripPadding +
                    index * _thumbnailExtent +
                    _thumbnailSize / 2 -
                    position.viewportDimension / 2)
                .clamp(position.minScrollExtent, position.maxScrollExtent);
        if (target == position.pixels) {
          return;
        }
        if (animate) {
          controller.animateTo(
            target,
            duration: _stripScrollDuration,
            curve: Curves.easeOutCubic,
          );
        } else {
          controller.jumpTo(target);
        }
      });
      return null;
    }, [index]);

    return Listener(
      // A wheel turns vertically only: it scrolls the strip all the same.
      onPointerSignal: (event) {
        if (event is! PointerScrollEvent || event.scrollDelta.dx != 0) {
          return;
        }
        GestureBinding.instance.pointerSignalResolver.register(event, (_) {
          final position = controller.position;
          controller.jumpTo(
            (position.pixels + event.scrollDelta.dy).clamp(
              position.minScrollExtent,
              position.maxScrollExtent,
            ),
          );
        });
      },
      child: SizedBox(
        height: _thumbnailSize + _stripPadding,
        child: ListView.builder(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(
            _stripPadding,
            0,
            _stripPadding,
            _stripPadding,
          ),
          itemExtent: _thumbnailExtent,
          itemCount: files.length,
          itemBuilder: (context, i) => Align(
            alignment: AlignmentDirectional.centerStart,
            child: _StripThumbnail(
              key: ValueKey(files[i].path),
              file: files[i],
              isShown: i == index,
              onTap: () => onShow(i),
            ),
          ),
        ),
      ),
    );
  }
}

class _StripThumbnail extends StatelessWidget {
  const _StripThumbnail({
    required this.file,
    required this.isShown,
    required this.onTap,
    super.key,
  });

  final FileEntry file;
  final bool isShown;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(12);
    return Tooltip(
      message: file.name,
      child: Semantics(
        selected: isShown,
        child: InkWell(
          borderRadius: radius,
          canRequestFocus: false,
          onTap: onTap,
          child: Container(
            width: _thumbnailSize,
            height: _thumbnailSize,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                color: isShown ? colors.primary : Colors.transparent,
                width: 2,
              ),
            ),
            child: _EntryThumbnail(entry: file),
          ),
        ),
      ),
    );
  }
}

/// A file's picture in the strip: its thumbnail once made, its icon
/// meanwhile or when it has none.
class _EntryThumbnail extends ConsumerWidget {
  const _EntryThumbnail({required this.entry});

  final FileEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final icon = Center(
      child: FilesEntryIcon(entry: entry, size: 32, isDimmed: entry.isHidden),
    );
    final thumbnail = ref.watch(fileThumbnailProvider(entry.path)).value;
    return LayoutBuilder(
      builder: (context, constraints) {
        final pixels =
            (constraints.biggest.shortestSide *
                    MediaQuery.devicePixelRatioOf(context))
                .round()
                .clamp(1, 1024);
        final picture = switch (thumbnail) {
          ImageFileThumbnail(:final path, :final isPage) => Image(
            // Decoded small, its aspect kept: within the square for a page,
            // within twice it for a picture so its short side still covers.
            image: ResizeImage(
              FileImage(File(path)),
              width: isPage ? pixels : pixels * 2,
              height: isPage ? pixels : pixels * 2,
              policy: ResizeImagePolicy.fit,
            ),
            // A page whole, a picture filling its square.
            fit: isPage ? BoxFit.contain : BoxFit.cover,
            errorBuilder: (context, error, stackTrace) => icon,
          ),
          SvgFileThumbnail(:final path) => Padding(
            padding: const EdgeInsets.all(4),
            child: SvgPicture(
              NormalizingSvgFileLoader(File(path)),
              renderingStrategy: RenderingStrategy.raster,
            ),
          ),
          null => null,
        };
        if (picture == null) {
          return icon;
        }
        return Opacity(
          opacity: entry.isHidden ? 0.5 : 1,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: picture,
          ),
        );
      },
    );
  }
}
