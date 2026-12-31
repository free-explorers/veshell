import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/util/normalizing_svg_file_loader.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// A site's large icon, else its [favicon], else the [fallback] (the globe): an
/// SVG as it is drawn, a picture with rounded corners (an `apple-touch-icon`
/// is a full square, which iOS rounds).
class BrowserSiteIcon extends StatelessWidget {
  const BrowserSiteIcon({
    required this.icon,
    required this.favicon,
    required this.size,
    this.fallback,
    super.key,
  });

  final String icon;
  final String favicon;
  final double size;
  final Widget? fallback;

  static bool _exists(String path) =>
      path.isNotEmpty && File(path).existsSync();

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: !_exists(icon)
        ? _favicon(context)
        : icon.endsWith('.svg')
        // Through the shell's loader: `SvgPicture.file` ignores a
        // stylesheet, so shapes styled by class would all draw black.
        ? SvgPicture(
            NormalizingSvgFileLoader(File(icon)),
            width: size,
            height: size,
            errorBuilder: (context, _, _) => _favicon(context),
          )
        : ClipRRect(
            borderRadius: BorderRadius.circular(size * 0.22),
            child: Image.file(
              File(icon),
              width: size,
              height: size,
              fit: BoxFit.contain,
              errorBuilder: (context, _, _) => _favicon(context),
            ),
          ),
  );

  Widget _favicon(BuildContext context) => _exists(favicon)
      ? AppIconByPath(path: favicon)
      : fallback ??
            ShellIcon(
              MdiIcons.web,
              size: size,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            );
}
