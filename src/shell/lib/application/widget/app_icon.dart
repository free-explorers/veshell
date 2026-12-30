import 'dart:async';
import 'dart:convert';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/icon_file_from_query.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/application/provider/png_pixel_size.dart';
import 'package:shell/application/util/icon_size.dart';
import 'package:shell/application/widget/grid_fit_svg_icon.dart';
import 'package:shell/application/widget/letter_app_icon.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// Below this fraction of the icon box, a raster icon is not stretched to the
/// box but shown at its own size on a plate (see [_PlatedRasterIcon]).
const _plateThreshold = 0.7;

class AppIconByPath extends StatelessWidget {
  const AppIconByPath({required this.path, this.title, super.key});

  final String? path;

  /// The application name used to draw the letter fallback.
  final String? title;

  @override
  Widget build(BuildContext context) {
    final label = title?.trim();
    // A native application's own icon, in the folders' color.
    if (nativeAppIconAsset(path) case final asset?) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final side = constraints.biggest.shortestSide;
          return SvgPicture.asset(
            asset,
            width: side.isFinite ? side : null,
            height: side.isFinite ? side : null,
            theme: SvgTheme(
              currentColor: Theme.of(context).colorScheme.primary,
            ),
            semanticsLabel: label,
          );
        },
      );
    }
    if (path == null || path!.isEmpty) {
      return label == null || label.isEmpty
          ? const SizedBox()
          : LetterAppIcon(title: label);
    }

    return LayoutBuilder(
      builder: (context, constraints) => Consumer(
        builder: (context, ref, _) => _buildIcon(
          context,
          ref,
          path!,
          label,
          constraints.biggest.shortestSide,
        ),
      ),
    );
  }

  Widget _buildIcon(
    BuildContext context,
    WidgetRef ref,
    String path,
    String? label,
    double logicalSize,
  ) {
    if (logicalSize <= 0) return const SizedBox();

    // Snap to a physical-pixel bucket so the resolution and pixel caches stay
    // bounded, and decode at the device pixel ratio so icons are crisp on
    // HiDPI displays.
    final bucket = iconPhysicalBucket(
      logicalSize,
      MediaQuery.devicePixelRatioOf(context),
    );

    final icon = ref.watch(
      iconFileFromQueryProvider(
        IconQuery(name: path, size: bucket, extensions: const ['svg', 'png']),
      ),
    );
    final iconFile = icon.value;
    if (iconFile == null) {
      // A pending lookup is not a missing icon: show nothing until the theme
      // has answered, then the letter fallback if it found no file.
      if (icon.isLoading) return const SizedBox();
      return label == null || label.isEmpty
          ? const SizedBox()
          : LetterAppIcon(title: label);
    }

    // Let the image widgets own their decoded frames. In particular, a
    // RawImage using a provider-owned ui.Image can lose its handle when the
    // provider is rebuilt during icon-theme initialization at session start.
    if (iconFile.path.endsWith('.svg')) {
      // Grid-fitted, so the icon stays crisp at fractional scales; it falls
      // back to flutter_svg (through the CSS-normalizing loader) for what the
      // fitter cannot draw. A symbolic icon (an application that only ships
      // `-symbolic` ones) is tinted with the ambient `IconTheme` colour.
      return GridFitSvgIcon(file: iconFile, size: logicalSize);
    }
    // A PNG cannot be grid-fitted: it is scaled down when drawn, with mipmaps
    // (`Image`'s default medium filter quality), the sharpest a fixed-size
    // image gets at a fractional scale. So it is decoded at its own size, not
    // at the bucket: the engine's decode-time resize (`cacheWidth`) is
    // bilinear without mipmaps, and from a picture several times the box (a
    // 194 px favicon in a 32 px tab) it keeps one pixel in a few and draws
    // jagged edges. The decoded frame lives in Flutter's global `ImageCache`,
    // keyed by the file alone, whatever size the icon is shown at.
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final pixelSize = ref.watch(pngPixelSizeProvider(iconFile.path));
    if (pixelSize != null &&
        pixelSize.longestSide <
            logicalSize * devicePixelRatio * _plateThreshold) {
      return _PlatedRasterIcon(
        image: FileImage(iconFile),
        size: pixelSize / devicePixelRatio,
        label: label,
      );
    }
    // A PNG a little smaller than the box keeps its own size; `contain` brings
    // it up to the icon box like every SVG. Much smaller ones are plated above
    // instead: stretched, they blur. Only a huge one is decoded smaller
    // (1024 px art at half, which the bilinear resize still does cleanly).
    return Image.file(
      iconFile,
      cacheWidth: rasterIconCacheWidth(pixelSize, bucket),
      fit: BoxFit.contain,
    );
  }
}

/// An icon that has no file: [data] is a PNG in base64, drawn as
/// [AppIconByPath] draws one.
class AppIconByData extends HookWidget {
  const AppIconByData({required this.data, super.key});

  final String data;

  @override
  Widget build(BuildContext context) {
    final bytes = useMemoized(() => base64Decode(data), [data]);
    final image = useMemoized(() => MemoryImage(bytes), [bytes]);
    // The image cache would hold it after its tile is gone.
    useEffect(
      () =>
          () => unawaited(image.evict()),
      [image],
    );
    final pixelSize = readPngPixelSize(bytes);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) =>
          pixelSize != null &&
              pixelSize.longestSide <
                  constraints.biggest.shortestSide *
                      devicePixelRatio *
                      _plateThreshold
          ? _PlatedRasterIcon(
              image: image,
              size: pixelSize / devicePixelRatio,
              label: null,
            )
          : Image(image: image, fit: BoxFit.contain, gaplessPlayback: true),
    );
  }
}

class AppIconById extends ConsumerWidget {
  const AppIconById({
    required this.id,
    super.key,
    this.fallback = const ShellIcon(MdiIcons.helpCircle),
  });

  final String? id;

  /// Shown while the desktop entry is unknown, or when it names no title.
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (id == null) {
      return fallback;
    }

    return ref
        .watch(localizedDesktopEntryForIdProvider(id!))
        .maybeWhen(
          data: (entry) {
            if (entry == null) {
              return fallback;
            }
            final title = entry.entries[DesktopEntryKey.name.string];
            final iconPath = entry.entries[DesktopEntryKey.icon.string];
            if (title == null || title.trim().isEmpty) {
              return fallback;
            }
            return AppIconByPath(path: iconPath, title: title);
          },
          orElse: () => fallback,
        );
  }
}

/// A raster icon too small for its box, at its own pixel size on a rounded
/// plate that fills the box: stretching it would blur it (the 48 px legacy
/// theme icons, `/usr/share/pixmaps`), and painting it bare would leave it
/// small among full-size icons. The plate matches [LetterAppIcon]'s shape.
class _PlatedRasterIcon extends StatelessWidget {
  const _PlatedRasterIcon({
    required this.image,
    required this.size,
    required this.label,
  });

  final ImageProvider image;

  /// The icon's own size, in logical pixels.
  final Size size;

  final String? label;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final boxSize = constraints.biggest.shortestSide;
        return Semantics(
          label: label,
          image: true,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(boxSize * 0.22),
            ),
            child: Center(
              child: Image(
                image: image,
                width: size.width,
                height: size.height,
              ),
            ),
          ),
        );
      },
    );
  }
}
