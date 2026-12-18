import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/util/normalizing_svg_file_loader.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// A page's icon, the globe without one (or without its file).
class BrowserFavicon extends StatelessWidget {
  const BrowserFavicon({required this.path, required this.size, super.key});

  final String path;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: path.isNotEmpty && File(path).existsSync()
        ? AppIconByPath(path: path)
        : ShellIcon(
            MdiIcons.web,
            size: size,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
  );
}

/// A site's large icon, else its favicon: an SVG as it is drawn, a picture
/// with rounded corners (an `apple-touch-icon` is a full square, which iOS
/// rounds). [largeSize], when given, is the large icon's size, [size] the
/// favicon's.
class BrowserSiteIcon extends StatelessWidget {
  const BrowserSiteIcon({
    required this.icon,
    required this.favicon,
    required this.size,
    this.largeSize,
    super.key,
  });

  final String icon;
  final String favicon;
  final double size;
  final double? largeSize;

  @override
  Widget build(BuildContext context) {
    final fallback = BrowserFavicon(path: favicon, size: size);
    if (icon.isEmpty || !File(icon).existsSync()) {
      return fallback;
    }
    final dimension = largeSize ?? size;
    return SizedBox.square(
      dimension: dimension,
      child: icon.endsWith('.svg')
          // Through the shell's loader: `SvgPicture.file` ignores a
          // stylesheet, so shapes styled by class would all draw black.
          ? SvgPicture(
              NormalizingSvgFileLoader(File(icon)),
              width: dimension,
              height: dimension,
              errorBuilder: (_, _, _) => fallback,
            )
          : ClipRRect(
              borderRadius: BorderRadius.circular(dimension * 0.22),
              child: Image.file(
                File(icon),
                width: dimension,
                height: dimension,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => fallback,
              ),
            ),
    );
  }
}
