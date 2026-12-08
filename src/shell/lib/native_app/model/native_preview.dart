import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:shell/shared/util/file.dart';
import 'package:shell/shared/widget/frosted_surface.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_preview_path.dart';

/// Blur of the stored preview, in its own pixels; the compositor's
/// `STORED_SIGMA` (`src/embedder/capture/window_preview.rs`).
const _storedSigma = 1.0;

/// A baked preview: its size in pixels and its straight-alpha RGBA pixels.
typedef BakedPreview = ({int width, int height, Uint8List pixels});

/// Turns one frame of a native tile ([pixels]: premultiplied RGBA, one pixel
/// per logical pixel, [width] × [height]) into its stored preview, exactly as
/// the compositor bakes a Wayland window's (`bake_preview`): averaged down to
/// one pixel per frost sigma, so no readable content survives, then blurred
/// by one more pixel and un-premultiplied. `null` when the frame has nothing
/// to show (fully transparent, or one plain colour).
BakedPreview? bakeNativePreview(int width, int height, Uint8List pixels) {
  if (width <= 0 || height <= 0 || pixels.length < width * height * 4) {
    return null;
  }
  final pitch = frostSigmaFor(ui.Size(width.toDouble(), height.toDouble()));
  final outWidth = math.max(1, (width / pitch).ceil());
  final outHeight = math.max(1, (height / pitch).ceil());
  final averaged = _areaAverage(width, height, pixels, outWidth, outHeight);
  if (_isBlank(averaged)) {
    return null;
  }
  final blurred = _gaussianBlur(outWidth, outHeight, averaged, _storedSigma);
  _unpremultiply(blurred);
  return (width: outWidth, height: outHeight, pixels: blurred);
}

Uint8List _areaAverage(
  int width,
  int height,
  Uint8List pixels,
  int outWidth,
  int outHeight,
) {
  (int, int) span(int index, int out, int source) {
    final start = index * source ~/ out;
    final end = math.min(
      source,
      math.max(start + 1, (index + 1) * source ~/ out),
    );
    return (start, end);
  }

  final out = Uint8List(outWidth * outHeight * 4);
  for (var outY = 0; outY < outHeight; outY++) {
    final (rowStart, rowEnd) = span(outY, outHeight, height);
    for (var outX = 0; outX < outWidth; outX++) {
      final (columnStart, columnEnd) = span(outX, outWidth, width);
      final sum = [0, 0, 0, 0];
      for (var y = rowStart; y < rowEnd; y++) {
        for (var x = columnStart; x < columnEnd; x++) {
          final index = (y * width + x) * 4;
          for (var channel = 0; channel < 4; channel++) {
            sum[channel] += pixels[index + channel];
          }
        }
      }
      final count = (rowEnd - rowStart) * (columnEnd - columnStart);
      final index = (outY * outWidth + outX) * 4;
      for (var channel = 0; channel < 4; channel++) {
        out[index + channel] = (sum[channel] / count).round();
      }
    }
  }
  return out;
}

bool _isBlank(Uint8List pixels) {
  if (pixels.isEmpty) {
    return true;
  }
  var transparent = true;
  var plain = true;
  for (var index = 0; index < pixels.length; index += 4) {
    if (pixels[index + 3] != 0) {
      transparent = false;
    }
    for (var channel = 0; channel < 4; channel++) {
      if ((pixels[index + channel] - pixels[channel]).abs() > 2) {
        plain = false;
      }
    }
    if (!transparent && !plain) {
      return false;
    }
  }
  return true;
}

Uint8List _gaussianBlur(int width, int height, Uint8List pixels, double sigma) {
  final radius = (sigma * 3).ceil();
  final kernel = [
    for (var offset = -radius; offset <= radius; offset++)
      math.exp(-(offset * offset) / (2 * sigma * sigma)),
  ];
  final total = kernel.reduce((a, b) => a + b);
  for (var index = 0; index < kernel.length; index++) {
    kernel[index] /= total;
  }

  Float64List pass(Float64List source, {required bool horizontal}) {
    final out = Float64List(source.length);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final target = (y * width + x) * 4;
        for (var tap = 0; tap < kernel.length; tap++) {
          final offset = tap - radius;
          final sx = horizontal ? (x + offset).clamp(0, width - 1) : x;
          final sy = horizontal ? y : (y + offset).clamp(0, height - 1);
          final index = (sy * width + sx) * 4;
          for (var channel = 0; channel < 4; channel++) {
            out[target + channel] += source[index + channel] * kernel[tap];
          }
        }
      }
    }
    return out;
  }

  final source = Float64List.fromList([
    for (final value in pixels) value * 1.0,
  ]);
  final blurred = pass(pass(source, horizontal: true), horizontal: false);
  return Uint8List.fromList([
    for (final value in blurred) value.round().clamp(0, 255),
  ]);
}

void _unpremultiply(Uint8List pixels) {
  for (var index = 0; index < pixels.length; index += 4) {
    final alpha = pixels[index + 3];
    if (alpha == 0 || alpha == 255) {
      continue;
    }
    for (var channel = 0; channel < 3; channel++) {
      pixels[index + channel] = math.min(
        255,
        (pixels[index + channel] * 255 + alpha ~/ 2) ~/ alpha,
      );
    }
  }
}

/// Stores the last frame of the native tile [windowId] as its preview, next
/// to the Wayland tiles' ones: [image] is baked ([bakeNativePreview]) and
/// written as `<uuid>.png`, readable by the user only, with a layout that
/// fills the tile. Returns whether a preview was written; a blank frame keeps
/// the previous one.
Future<bool> storeNativePreview(
  PersistentWindowId windowId,
  Directory directory,
  ui.Image image,
) async {
  final data = await image.toByteData();
  if (data == null) {
    return false;
  }
  final (width, height) = (image.width, image.height);
  final pixels = data.buffer.asUint8List();
  // A whole tile is millions of pixels: off the UI isolate, so closing the
  // tile does not drop frames of its own closing animation.
  final baked = await Isolate.run(
    () => bakeNativePreview(width, height, pixels),
  );
  if (baked == null) {
    return false;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    baked.pixels,
    baked.width,
    baked.height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final small = await completer.future;
  final png = await small.toByteData(format: ui.ImageByteFormat.png);
  small.dispose();
  if (png == null) {
    return false;
  }
  await directory.create(recursive: true);
  await setPathPermissions(directory.path, '700');
  final path = windowPreviewPath(windowId, directory);
  final temporary = File('$path.tmp');
  await temporary.writeAsBytes(png.buffer.asUint8List(), flush: true);
  await setPathPermissions(temporary.path, '600');
  await temporary.rename(path);
  await writeWindowPreviewLayout(
    windowId,
    directory,
    size: ui.Size(width.toDouble(), height.toDouble()),
    fullBleed: true,
  );
  return true;
}
