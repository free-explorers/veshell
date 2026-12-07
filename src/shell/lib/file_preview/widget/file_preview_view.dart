import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show FontLoader;

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/application/util/normalizing_svg_file_loader.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_preview/model/file_preview.dart';
import 'package:shell/file_preview/provider/file_preview.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/util/format_bytes.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/theme/provider/theme.dart';
import 'package:vector_graphics/vector_graphics_compat.dart'
    show RenderingStrategy;

/// Renders the preview of [path] in the overview's content slot.
class FilePreviewView extends ConsumerWidget {
  const FilePreviewView({required this.path, super.key});

  final DirectoryPath path;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final previewAsync = ref.watch(filePreviewProvider(path));
    return Material(
      borderRadius: BorderRadius.circular(surfaceRadius),
      clipBehavior: Clip.antiAlias,
      color: Theme.of(context).colorScheme.surface,
      child: previewAsync.when(
        data: (preview) => switch (preview) {
          TextFilePreview(:final content, :final isTruncated) => _TextPreview(
            content: content,
            isTruncated: isTruncated,
          ),
          ImageFilePreview(:final path) => _ImagePreview(path: path),
          SvgFilePreview(:final path) => _SvgPreview(path: path),
          BinaryFilePreview(:final hexDump, :final size) => _BinaryPreview(
            hexDump: hexDump,
            size: size,
          ),
          DocumentFilePreview(:final pages, :final pageCount) =>
            _DocumentPreview(pages: pages, pageCount: pageCount),
          final MediaFilePreview media => _MediaPreview(media: media),
          ArchiveFilePreview(:final entries, :final isTruncated) =>
            _ArchivePreview(entries: entries, isTruncated: isTruncated),
          FontFilePreview(:final path, :final name) => _FontPreview(
            path: path,
            name: name,
          ),
          MetadataFilePreview(
            :final name,
            :final size,
            :final modified,
            :final missingTool,
          ) =>
            _MetadataPreview(
              name: name,
              size: size,
              modified: modified,
              missingTool: missingTool,
            ),
          DirectoryFilePreview(:final name, :final entryCount) =>
            _DirectoryPreview(name: name, entryCount: entryCount),
          ErrorFilePreview(:final message) => _MessagePreview(
            icon: MdiIcons.alertCircleOutline,
            message: message,
          ),
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stackTrace) => _MessagePreview(
          icon: MdiIcons.alertCircleOutline,
          message: '$error',
        ),
      ),
    );
  }
}

class _TextPreview extends StatelessWidget {
  const _TextPreview({required this.content, required this.isTruncated});

  final String content;
  final bool isTruncated;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isTruncated) _InfoBar(label: context.l10n.previewTruncated),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              content,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ),
        ),
      ],
    );
  }
}

class _ImagePreview extends StatelessWidget {
  const _ImagePreview({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: Image.file(
          File(path),
          fit: BoxFit.contain,
          errorBuilder: (context, error, stackTrace) => _MessagePreview(
            icon: MdiIcons.imageBrokenVariant,
            message: context.l10n.cannotDecodeFile(p.basename(path)),
          ),
        ),
      ),
    );
  }
}

class _SvgPreview extends StatelessWidget {
  const _SvgPreview({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: SvgPicture(
          NormalizingSvgFileLoader(File(path)),
          renderingStrategy: RenderingStrategy.raster,
        ),
      ),
    );
  }
}

class _BinaryPreview extends StatelessWidget {
  const _BinaryPreview({required this.hexDump, required this.size});

  final String hexDump;
  final int size;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _InfoBar(label: context.l10n.binarySize(formatBytes(context, size))),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              hexDump,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ),
        ),
      ],
    );
  }
}

class _DocumentPreview extends StatelessWidget {
  const _DocumentPreview({required this.pages, required this.pageCount});

  final List<String> pages;
  final int pageCount;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _InfoBar(label: context.l10n.pageCount(pageCount)),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: pages.length,
            separatorBuilder: (context, index) => const SizedBox(height: 16),
            itemBuilder: (context, index) => Center(
              child: Material(
                // A page is paper, whatever the theme.
                color: Colors.white,
                elevation: 2,
                child: Image.file(
                  File(pages[index]),
                  fit: BoxFit.contain,
                  errorBuilder: (context, error, stackTrace) =>
                      const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MediaPreview extends StatelessWidget {
  const _MediaPreview({required this.media});

  final MediaFilePreview media;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = media.isVideo ? MdiIcons.movieOpenOutline : MdiIcons.music;
    final details = [
      if (media.duration case final duration?) _formatDuration(duration),
      if ((media.width, media.height) case (final int width, final int height))
        '$width × $height',
      ...media.codecs,
    ].join(' · ');
    final subtitle = [?media.artist, ?media.album].join(' · ');
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: switch (media.poster) {
                final poster? => ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.file(
                    File(poster),
                    fit: BoxFit.contain,
                    errorBuilder: (context, error, stackTrace) => ShellIcon(
                      icon,
                      size: 96,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
                null => ShellIcon(
                  icon,
                  size: 96,
                  color: theme.colorScheme.primary,
                ),
              },
            ),
          ),
          const SizedBox(height: 16),
          Text(
            media.title ?? media.name,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
          ],
          if (details.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              details,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// `m:ss`, or `h:mm:ss` from an hour.
String _formatDuration(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return hours > 0
      ? '$hours:${minutes.toString().padLeft(2, '0')}:$seconds'
      : '$minutes:$seconds';
}

class _ArchivePreview extends StatelessWidget {
  const _ArchivePreview({required this.entries, required this.isTruncated});

  final List<String> entries;
  final bool isTruncated;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _InfoBar(
          label: isTruncated
              ? context.l10n.manyItems
              : context.l10n.itemCount(entries.length),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: entries.length,
            itemExtent: 28,
            itemBuilder: (context, index) {
              final entry = entries[index];
              final isFolder = entry.endsWith('/');
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    ShellIcon(
                      isFolder ? MdiIcons.folderOutline : MdiIcons.fileOutline,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        entry,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// The families the previewed fonts are loaded under, by file version: a
/// font is loaded once per run.
final _loadedFonts = <String, Future<String>>{};

Future<String> _loadFont(String path) {
  final modified = File(path).lastModifiedSync().microsecondsSinceEpoch;
  return _loadedFonts.putIfAbsent('$path\u0000$modified', () async {
    final family = 'veshell-preview-${_loadedFonts.length}';
    final loader = FontLoader(family)
      ..addFont(File(path).readAsBytes().then(ByteData.sublistView));
    await loader.load();
    return family;
  });
}

class _FontPreview extends HookWidget {
  const _FontPreview({required this.path, required this.name});

  final String path;
  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final family = useFuture(useMemoized(() => _loadFont(path), [path]));
    if (family.hasError) {
      return _MessagePreview(
        icon: MdiIcons.formatFont,
        message: context.l10n.cannotDecodeFile(name),
      );
    }
    final fontFamily = family.data;
    if (fontFamily == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final sample = context.l10n.fontSample;
    final color = theme.colorScheme.onSurface;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: theme.textTheme.titleMedium),
          const SizedBox(height: 16),
          Text(
            'ABCDEFGHIJKLMNOPQRSTUVWXYZ\n'
            'abcdefghijklmnopqrstuvwxyz\n'
            '0123456789 &@?!',
            style: TextStyle(
              fontFamily: fontFamily,
              fontSize: 28,
              color: color,
            ),
          ),
          for (final size in const [48.0, 32.0, 20.0, 14.0]) ...[
            const SizedBox(height: 16),
            Text(
              sample,
              style: TextStyle(
                fontFamily: fontFamily,
                fontSize: size,
                color: color,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MetadataPreview extends StatelessWidget {
  const _MetadataPreview({
    required this.name,
    required this.size,
    required this.modified,
    required this.missingTool,
  });

  final String name;
  final int size;
  final DateTime modified;
  final String? missingTool;

  @override
  Widget build(BuildContext context) {
    return _NoPreview(
      icon: MdiIcons.fileOutline,
      title: name,
      lines: [
        formatBytes(context, size),
        context.l10n.modifiedAt(
          DateFormat.yMMMd(
            context.l10n.localeName,
          ).add_jm().format(modified.toLocal()),
        ),
        if (missingTool case final tool?)
          context.l10n.previewNeedsTool(tool)
        else
          context.l10n.noInlinePreview,
      ],
    );
  }
}

class _DirectoryPreview extends StatelessWidget {
  const _DirectoryPreview({required this.name, required this.entryCount});

  final String name;
  final int entryCount;

  @override
  Widget build(BuildContext context) {
    return _NoPreview(
      icon: MdiIcons.folderOutline,
      title: name,
      lines: [
        if (entryCount >= 1000)
          context.l10n.manyItems
        else
          context.l10n.itemCount(entryCount),
        context.l10n.openDirectoryHint,
      ],
    );
  }
}

class _MessagePreview extends StatelessWidget {
  const _MessagePreview({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return _NoPreview(icon: icon, title: message, lines: const []);
  }
}

class _NoPreview extends StatelessWidget {
  const _NoPreview({
    required this.icon,
    required this.title,
    required this.lines,
  });

  final IconData icon;
  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ShellIcon(icon, size: 64, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            for (final line in lines) ...[
              const SizedBox(height: 4),
              Text(
                line,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _InfoBar extends StatelessWidget {
  const _InfoBar({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text(label, style: theme.textTheme.labelMedium),
      ),
    );
  }
}
