import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show ByteData;
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shell/application/util/svg_css_inliner.dart';

/// An [SvgLoader] that reads [file], inlines its embedded CSS, normalizes the
/// resulting document, and then hands it to the usual `vector_graphics`
/// compiler and cache.
///
/// `SvgPicture.file` uses [SvgFileLoader], which feeds the raw document to a
/// parser that ignores `<style>` elements and `class` selectors. This loader
/// runs [inlineSvgCss] first, so stylesheet-styled icons - the Code - OSS icon
/// among them - keep their fills instead of rendering as a black square. It
/// then runs [normalizeSvgValues], so a value the compiler rejects (a `596`
/// weight from a variable font, a `text-decoration` shorthand) is rewritten
/// to one it accepts instead of throwing and leaving the image blank.
///
/// The (small) file read happens on the caller's isolate; the SVG parse and
/// tessellation still run in flutter_svg's isolate through the inherited
/// [SvgLoader] machinery, and the encoded result is cached by
/// [SvgLoader.cacheKey]. Equality is by path, theme and colour mapper, so a
/// rebuild that constructs a fresh [File] for the same path still hits the
/// cache instead of re-parsing the icon.
class NormalizingSvgFileLoader extends SvgLoader<String> {
  const NormalizingSvgFileLoader(this.file, {super.theme, super.colorMapper});

  final File file;

  @override
  Future<String?> prepareMessage(BuildContext? context) async {
    final bytes = await file.readAsBytes();
    return normalizeSvgValues(
      inlineSvgCss(utf8.decode(bytes, allowMalformed: true)),
    );
  }

  @override
  String provideSvg(String? message) => message ?? '';

  /// The loads in flight, and the documents the compiler rejected, by
  /// [cacheKey].
  static final _loading = <Object, Future<ByteData>>{};
  static final _rejected = <Object, (Object, StackTrace)>{};

  /// The compiled document, or the compiler's failure, for the caller alone.
  ///
  /// `flutter_svg`'s cache follows a load with a `then` of its own that has
  /// no error handler, so a document the compiler rejects (a value it does
  /// not support, broken XML) also surfaces as an unhandled error: logged,
  /// and a stop in a debugger, however the caller handles it. That stray copy
  /// is dropped in a zone of its own, and the caller gets the failure.
  ///
  /// The cache also keeps a failed load pending for good, in that zone,
  /// where a later caller would never hear of it: a load in flight is shared
  /// here, and a rejection remembered, so the cache is asked once.
  @override
  Future<ByteData> loadBytes(BuildContext? context) {
    final key = cacheKey(context);
    if (_rejected[key] case (final error, final stackTrace)) {
      return Future.error(error, stackTrace);
    }
    if (_loading[key] case final loading?) {
      return loading;
    }
    final result = Completer<ByteData>();
    _loading[key] = result.future;
    runZonedGuarded(() {
      unawaited(
        super
            .loadBytes(context)
            .then(
              (data) {
                unawaited(_loading.remove(key));
                result.complete(data);
              },
              onError: (Object error, StackTrace stackTrace) {
                unawaited(_loading.remove(key));
                _rejected[key] = (error, stackTrace);
                result.completeError(error, stackTrace);
              },
            ),
      );
    }, (error, stackTrace) {});
    return result.future;
  }

  @override
  bool operator ==(Object other) =>
      other is NormalizingSvgFileLoader &&
      other.file.path == file.path &&
      other.theme == theme &&
      other.colorMapper == colorMapper;

  @override
  int get hashCode => Object.hash(file.path, theme, colorMapper);
}
