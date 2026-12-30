import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/capture/provider/private_windows.dart';
import 'package:shell/capture/util/private_marks.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/theme/provider/theme.dart';

part 'private_tiles_reporter.g.dart';

/// What the compositor is told of private tiles
/// (`src/embedder/capture/private_mask.rs`).
abstract final class PrivateTiles {
  static const _channel = MethodChannel('platform', JSONMethodCodec());

  /// Has [PrivateMarks] tell where each frame shows them.
  static Future<void> connect() async {
    final address = await _channel.invokeMethod<int>('private_tiles_reporter');
    if (address != null) {
      PrivateMarks.instance.reportTo(address);
    }
  }

  /// Their [windows]: never shared.
  static Future<void> setWindows(ISet<MetaWindowId> windows) =>
      _channel.invokeMethod<void>('private_tiles_windows', {
        'metaWindowIds': windows.toList(),
      });

  /// What covers them: a surface of [color] with [icon], or with [label] over
  /// a tab.
  static Future<void> setStyle({
    required Color color,
    required Map<String, Object> icon,
    required Map<String, Object> label,
  }) => _channel.invokeMethod<void>('private_tiles_style', {
    'color': [color.r, color.g, color.b],
    'icon': icon,
    'label': label,
  });
}

/// Keeps the compositor told of the windows of private tiles, and of how
/// captures cover them. Alive for the session: the app root listens to it from
/// startup.
@riverpod
void privateTilesReporter(Ref ref) {
  ref.listen(
    privateWindowsProvider,
    (_, windows) => unawaited(PrivateTiles.setWindows(windows)),
    fireImmediately: true,
  );
  final (_, theme) = ref.watch(veshellThemeProvider);
  final l10n = ref.watch(shellLocalizationsProvider);
  final scale = ref.watch(
    connectedMonitorListProvider.select(
      (monitors) => monitors.fold(
        1.0,
        (scale, monitor) => monitor.scale > scale ? monitor.scale : scale,
      ),
    ),
  );
  var isCurrent = true;
  ref.onDispose(() => isCurrent = false);
  unawaited(() async {
    final color = theme.colorScheme.onSurfaceVariant;
    final icon = await _picture(_mark(48, color), scale);
    final label = await _picture(
      TextSpan(
        children: [
          _mark(18, color),
          TextSpan(
            text: '  ${l10n.privateTile}',
            style: theme.textTheme.bodyMedium?.copyWith(color: color),
          ),
        ],
      ),
      scale,
    );
    if (isCurrent) {
      await PrivateTiles.setStyle(
        color: theme.colorScheme.surface,
        icon: icon,
        label: label,
      );
    }
  }());
}

TextSpan _mark(double size, Color color) => TextSpan(
  text: String.fromCharCode(MdiIcons.incognito.codePoint),
  style: TextStyle(
    fontFamily: MdiIcons.incognito.fontFamily,
    package: MdiIcons.incognito.fontPackage,
    fontSize: size,
    height: 1,
    color: color,
  ),
);

/// [content] at [scale], as the compositor takes a picture.
Future<Map<String, Object>> _picture(TextSpan content, double scale) async {
  final painter = TextPainter(text: content, textDirection: TextDirection.ltr)
    ..layout();
  final width = (painter.width * scale).ceil();
  final height = (painter.height * scale).ceil();
  final recorder = ui.PictureRecorder();
  painter.paint(Canvas(recorder)..scale(scale), Offset.zero);
  final picture = recorder.endRecording();
  painter.dispose();
  final image = await picture.toImage(width, height);
  picture.dispose();
  // Premultiplied.
  final pixels = await image.toByteData();
  image.dispose();
  return {
    'width': width,
    'height': height,
    'logicalWidth': width / scale,
    'logicalHeight': height / scale,
    'pixels': base64Encode(pixels!.buffer.asUint8List()),
  };
}
