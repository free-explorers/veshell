import 'dart:ui';

/// Icon decode buckets, in physical pixels.
///
/// App icons are requested from layouts at arbitrary sizes (an `AspectRatio`,
/// a panel cell, a window header…). Decoding at every distinct request size is
/// what made the old icon cache grow without bound, so requests are snapped up
/// to one of these buckets instead. The steps stay small enough that a scaled
/// bucket is visually indistinguishable from the exact size.
const iconPixelBuckets = <int>[16, 24, 32, 48, 64, 96, 128, 256];

/// The physical-pixel size an icon should be decoded at for [logicalSize].
///
/// [devicePixelRatio] comes from the view. The shell used to decode at the
/// logical size and let the compositor upscale, which is blurry on HiDPI;
/// multiplying by the device pixel ratio keeps icons crisp and makes a
/// [logicalSize] map to a stable bucket rather than to every integer the
/// layout can produce.
int iconPhysicalBucket(double logicalSize, double devicePixelRatio) {
  final physical = (logicalSize * devicePixelRatio).ceil();
  for (final bucket in iconPixelBuckets) {
    if (physical <= bucket) {
      return bucket;
    }
  }
  return iconPixelBuckets.last;
}

/// The width a raster icon is decoded at, at most, in physical pixels: twice
/// the largest bucket. A larger picture (1024 px app art) is decoded at this
/// width to bound the image cache; a resize by half stays clean.
const maxDecodedIconPixels = 512;

/// The `cacheWidth` for a raster icon of [pixelSize] (`null` when unknown)
/// shown in [bucket] physical pixels: none, so it is decoded at its own size,
/// up to [maxDecodedIconPixels].
///
/// The engine's decode-time resize is bilinear without mipmaps: from a
/// picture several times the box (a 194 px favicon in a 32 px tab) it keeps
/// one pixel in a few and draws jagged edges. Decoded at its own size, the
/// icon is scaled down when drawn, with mipmaps (`FilterQuality.medium`).
/// An icon of unknown size is decoded at [bucket].
int? rasterIconCacheWidth(Size? pixelSize, int bucket) {
  if (pixelSize == null) return bucket;
  return pixelSize.width > maxDecodedIconPixels ? maxDecodedIconPixels : null;
}
