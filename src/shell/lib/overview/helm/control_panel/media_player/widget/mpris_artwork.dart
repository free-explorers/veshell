import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// The image of an MPRIS track's art, or `null` when it has none the shell can
/// load.
///
/// MPRIS advertises art as a `file://` or `http(s)://` URL; some players send a
/// bare path. Anything else gives no image.
ImageProvider? mprisArtworkImage(String? url) {
  if (url == null || url.isEmpty) {
    return null;
  }
  final uri = Uri.tryParse(url);
  if (uri == null) {
    return null;
  }
  return switch (uri.scheme) {
    'file' => FileImage(File.fromUri(uri)),
    'http' || 'https' => NetworkImage(url),
    '' => FileImage(File(url)),
    _ => null,
  };
}
