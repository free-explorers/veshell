import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/application/util/normalizing_svg_file_loader.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_preview/model/file_preview.dart';
import 'package:shell/file_preview/model/preview_tools.dart';
import 'package:shell/l10n/l10n.dart';

part 'file_preview.g.dart';

/// Largest prefix read for a text preview.
const int textPreviewByteLimit = 256 * 1024;

/// Prefix read to decide whether a file is text or binary.
const int _sniffByteLimit = 8 * 1024;

/// Bytes shown in a binary hex dump.
const _hexDumpByteLimit = 512;

/// Entries counted for a directory summary before it is reported as capped.
const _directoryCountLimit = 1000;

const _rasterImageExtensions = {
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'bmp',
  'ico',
  'wbmp',
};

const _svgExtensions = {'svg'};

/// Markdown files, rendered as they are.
const _markdownExtensions = {'md', 'markdown'};

/// What the helper makes of an archive, compressed tarballs included.
const _archiveKind = ('archive', Duration(seconds: 15));

/// The kind `veshell preview` makes of a file, by its extension, and the
/// longest it may take.
final Map<String, (String, Duration)> _helperKinds = {
  for (final (kind, extensions) in const [
    (('pdf', Duration(seconds: 30)), ['pdf']),
    // Documents read as Markdown: office, OpenDocument, RTF, EPUB.
    (
      ('document', Duration(seconds: 30)),
      [
        'doc',
        'docx',
        'docm',
        'odt',
        'ods',
        'odp',
        'rtf',
        'epub',
        'xls',
        'xlsx',
        'xlsm',
        'xlsb',
        'ppt',
        'pptx',
        'pptm',
      ],
    ),
    (
      ('video', Duration(seconds: 20)),
      [
        'mp4',
        'm4v',
        'mkv',
        'webm',
        'mov',
        'avi',
        'wmv',
        'flv',
        'mpg',
        'mpeg',
        'm2ts',
        'mts',
        'ogv',
        '3gp',
      ],
    ),
    (
      ('audio', Duration(seconds: 20)),
      [
        'mp3',
        'flac',
        'ogg',
        'oga',
        'opus',
        'm4a',
        'aac',
        'wav',
        'wma',
        'aif',
        'aiff',
        'ape',
        'mka',
      ],
    ),
    // Images Flutter cannot decode, converted to PNG.
    (('image', Duration(seconds: 20)), ['tif', 'tiff', 'tga']),
    (
      _archiveKind,
      ['zip', 'jar', 'apk', '7z', 'tar', 'tgz', 'tbz', 'tbz2', 'txz', 'tzst'],
    ),
  ])
    for (final extension in extensions) extension: kind,
};

/// Compressed tarballs, named by a double extension.
const _tarballSuffixes = {'.tar.gz', '.tar.bz2', '.tar.xz', '.tar.zst'};

const _fontExtensions = {'ttf', 'otf'};

/// The version of what `veshell preview` writes: a change to it makes the
/// cached previews stale.
const _helperFormat = 1;

/// Where previews keep what the helper makes: `preview/` in the compositor's
/// cache directory (`VESHELL_CACHE_DIR`, else `$XDG_CACHE_HOME/veshell`).
@Riverpod(keepAlive: true)
PreviewCache previewCache(Ref ref) {
  final environment = Platform.environment;
  final cacheDirectory = switch (environment['VESHELL_CACHE_DIR']) {
    final String path when path.isNotEmpty => path,
    _ => p.join(switch (environment['XDG_CACHE_HOME']) {
      final String path when path.isNotEmpty && p.isAbsolute(path) => path,
      _ => p.join(environment['HOME'] ?? '/', '.cache'),
    }, 'veshell'),
  };
  return PreviewCache(p.join(cacheDirectory, 'preview'));
}

/// The command that previews a file, followed by its kind, the file and the
/// output directory: `veshell preview`, the compositor's own binary. Once the
/// binary is replaced (a reinstall in a running session), its path reads
/// `… (deleted)`: the running one is reached through `/proc/self/exe`, as the
/// compositor's own helpers are (`own_executable`).
@Riverpod(keepAlive: true)
List<String> previewHelperCommand(Ref ref) {
  final executable = Platform.resolvedExecutable;
  return [
    if (File(executable).existsSync()) executable else '/proc/self/exe',
    'preview',
  ];
}

/// Builds the preview for [path]. The result is cached by the provider while
/// the selection stays on this path. A preview made in steps, a PDF's pages,
/// comes as it grows: the first page shows while the next are rendered.
@riverpod
Stream<FilePreview> filePreview(Ref ref, DirectoryPath path) {
  final previews = StreamController<FilePreview>();
  unawaited(
    _filePreview(ref, path, onStep: previews.add)
        .then(previews.add, onError: previews.addError)
        .whenComplete(previews.close),
  );
  return previews.stream;
}

/// The preview of [path], each step of it made before going to [onStep].
Future<FilePreview> _filePreview(
  Ref ref,
  DirectoryPath path, {
  required void Function(FilePreview preview) onStep,
}) async {
  // Everything read from `ref` before the first wait: the preview may be
  // dropped meanwhile, and a dropped `ref` cannot be read.
  final l10n = ref.read(shellLocalizationsProvider);
  final cache = ref.read(previewCacheProvider);
  final job = PreviewJob(ref.read(previewHelperCommandProvider));
  ref.onDispose(job.cancel);
  final file = File(path.path);
  final FileStat stat;
  try {
    // Asynchronous on purpose: stat'ing synchronously would block the frame.
    // ignore: avoid_slow_async_io
    stat = await file.stat();
  } on FileSystemException catch (error) {
    return FilePreview.error(message: error.message);
  }
  if (stat.type == FileSystemEntityType.notFound) {
    return FilePreview.error(message: l10n.fileNotFound(path.path));
  }

  final name = p.basename(path.path);
  if (stat.type == FileSystemEntityType.directory) {
    final entryCount = await Directory(
      path.path,
    ).list().take(_directoryCountLimit).length;
    return FilePreview.directory(name: name, entryCount: entryCount);
  }

  final extension = _extensionOf(name);
  if (_svgExtensions.contains(extension)) {
    return await svgCompiles(path.path)
        ? FilePreview.svg(path: path.path)
        : FilePreview.error(message: l10n.cannotDecodeFile(name));
  }
  if (_rasterImageExtensions.contains(extension)) {
    return FilePreview.image(path: path.path);
  }
  if (_fontExtensions.contains(extension)) {
    return FilePreview.font(path: path.path, name: name);
  }

  if (_markdownExtensions.contains(extension)) {
    try {
      final bytes = await _readPrefix(file, textPreviewByteLimit);
      return FilePreview.markdown(
        content: utf8.decode(bytes, allowMalformed: true),
        isTruncated: stat.size > bytes.length,
      );
    } on FileSystemException catch (error) {
      return FilePreview.error(message: error.message);
    }
  }

  if (_helperKindOf(name, extension) case (final kind, final timeout)?) {
    try {
      return await _helperPreview(
        job,
        cache,
        kind: kind,
        timeout: timeout,
        onStep: onStep,
        path: path.path,
        name: name,
        stat: stat,
      );
    } on Exception {
      // The helper could not read it: a damaged or unsupported file, or a
      // codec GStreamer lacks.
      return FilePreview.metadata(
        name: name,
        size: stat.size,
        modified: stat.modified,
      );
    }
  }

  try {
    return await _readTextOrBinary(
      file,
      name: name,
      size: stat.size,
      modified: stat.modified,
    );
  } on FileSystemException catch (error) {
    return FilePreview.error(message: error.message);
  }
}

/// How a file shows in a folder's grid.
sealed class FileThumbnail {
  const FileThumbnail();
}

/// An image file the shell decodes itself, small.
class ImageFileThumbnail extends FileThumbnail {
  const ImageFileThumbnail(this.path, {required this.isPage});

  final String path;

  /// A document's page: shown whole, not cropped.
  final bool isPage;
}

/// An SVG drawn small.
class SvgFileThumbnail extends FileThumbnail {
  const SvgFileThumbnail(this.path);

  final String path;
}

/// The helper's kinds that make a thumbnail.
const _thumbnailKinds = {'pdf', 'video', 'audio', 'image'};

/// Thumbnails made at once: a folder of videos starts no more processes.
final _thumbnailSlots = _Slots(2);

/// The picture of [path] in a folder's grid, or null for its icon: the image
/// itself when the shell decodes it, else one `veshell preview` makes (a
/// PDF's first page, a video's frame, a song's cover), cached.
@riverpod
Future<FileThumbnail?> fileThumbnail(Ref ref, DirectoryPath path) async {
  final name = p.basename(path.path);
  final extension = _extensionOf(name);
  if (_rasterImageExtensions.contains(extension)) {
    return ImageFileThumbnail(path.path, isPage: false);
  }
  if (_svgExtensions.contains(extension)) {
    return await svgCompiles(path.path) ? SvgFileThumbnail(path.path) : null;
  }
  final kind = _helperKindOf(name, extension)?.$1;
  if (kind == null || !_thumbnailKinds.contains(kind)) {
    return null;
  }
  // Read before the first wait: a thumbnail scrolled away is dropped, and a
  // dropped `ref` cannot be read.
  final cache = ref.read(previewCacheProvider);
  final job = PreviewJob(ref.read(previewHelperCommandProvider));
  ref.onDispose(job.cancel);
  try {
    // Asynchronous on purpose: stat'ing synchronously would block the frame.
    // ignore: avoid_slow_async_io
    final stat = await File(path.path).stat();
    if (stat.type != FileSystemEntityType.file) {
      return null;
    }
    final (directory, preview) = await _cachedHelperRun(
      cache,
      recipe: 'thumbnail-$kind',
      kind: kind,
      path: path.path,
      stat: stat,
      run: (directory) => _thumbnailSlots.use(
        () => job.run([
          'thumbnail-$kind',
          path.path,
          directory.path,
        ], timeout: const Duration(seconds: 15)),
      ),
    );
    return switch (preview) {
      {'kind': 'image', 'file': final String file} => ImageFileThumbnail(
        p.join(directory.path, file),
        isPage: kind == 'pdf',
      ),
      _ => null,
    };
  } on Exception {
    // Unreadable, or scrolled away: its icon.
    return null;
  }
}

/// Whether the SVG at [path] compiles. An SVG the compiler rejects is shown
/// as an error or an icon, never handed to `SvgPicture`: the widget path of
/// `vector_graphics` leaves its failure unhandled (a debugger stops on it).
Future<bool> svgCompiles(String path) async {
  try {
    final info = await vg.loadPicture(
      NormalizingSvgFileLoader(File(path)),
      null,
    );
    info.picture.dispose();
    return true;
    // Any failure of the compiler: it throws errors as well as exceptions.
    // ignore: avoid_catches_without_on_clauses
  } catch (_) {
    return false;
  }
}

/// Runs at most [count] tasks at once, the others waiting in turn.
class _Slots {
  _Slots(this.count);

  final int count;
  var _busy = 0;
  final _waiting = <Completer<void>>[];

  Future<T> use<T>(Future<T> Function() task) async {
    if (_busy < count) {
      _busy++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      return await task();
    } finally {
      if (_waiting.isNotEmpty) {
        // The slot passes on: still busy.
        _waiting.removeAt(0).complete();
      } else {
        _busy--;
      }
    }
  }
}

/// The kind `veshell preview` makes of a file of this [name] and
/// [extension], and the longest it may take, if it previews it.
(String, Duration)? _helperKindOf(String name, String extension) =>
    _helperKinds[extension] ??
    (_tarballSuffixes.any(name.toLowerCase().endsWith) ? _archiveKind : null);

/// The file the helper describes its preview in.
const _previewFile = 'preview.json';

/// Runs the helper's [recipe] on the file at [path] into its cache entry,
/// unless the entry is there already: the entry, with what the helper said of
/// the file (its `preview.json`).
Future<(Directory, Object?)> _cachedHelperRun(
  PreviewCache cache, {
  required String recipe,
  required String kind,
  required String path,
  required FileStat stat,
  required Future<void> Function(Directory directory) run,
}) async {
  final directory = await cache.entry('$recipe-$_helperFormat', path, stat, (
    directory,
  ) async {
    await run(directory);
    if (!File(p.join(directory.path, _previewFile)).existsSync()) {
      throw PreviewToolFailed(kind, 0);
    }
  });
  final preview = jsonDecode(
    await File(p.join(directory.path, _previewFile)).readAsString(),
  );
  return (directory, preview);
}

Future<FilePreview> _helperPreview(
  PreviewJob job,
  PreviewCache cache, {
  required String kind,
  required Duration timeout,
  required void Function(FilePreview preview) onStep,
  required String path,
  required String name,
  required FileStat stat,
}) async {
  final (directory, json) = await _cachedHelperRun(
    cache,
    recipe: kind,
    kind: kind,
    path: path,
    stat: stat,
    run: (directory) {
      // The pages as they are written, `{"page":…,"pageCount":…}` a line.
      final pages = <String>[];
      void onLine(String line) {
        try {
          if (jsonDecode(line) case {
            'page': final String page,
            'pageCount': final int pageCount,
          }) {
            pages.add(p.join(directory.path, page));
            onStep(
              FilePreview.document(pages: [...pages], pageCount: pageCount),
            );
          }
        } on FormatException {
          // Not a step: nothing to show yet.
        }
      }

      return job.run(
        [kind, path, directory.path],
        timeout: timeout,
        onLine: onLine,
      );
    },
  );
  final preview = json! as Map<String, dynamic>;
  String inside(Object? file) => p.join(directory.path, file! as String);
  String? optional(Object? value) => value as String?;
  return switch (preview['kind']) {
    'pages' => FilePreview.document(
      pages: [
        for (final page in preview['pages'] as List<dynamic>) inside(page),
      ],
      pageCount: preview['pageCount'] as int,
    ),
    'markdown' => FilePreview.markdown(
      content: await File(inside(preview['file'])).readAsString(),
      isTruncated: preview['isTruncated'] as bool? ?? false,
    ),
    'media' => FilePreview.media(
      path: path,
      name: name,
      isVideo: preview['isVideo'] as bool? ?? false,
      poster: switch (preview['poster']) {
        final String poster => inside(poster),
        _ => null,
      },
      duration: switch (preview['durationMs']) {
        final int milliseconds => Duration(milliseconds: milliseconds),
        _ => null,
      },
      width: preview['width'] as int?,
      height: preview['height'] as int?,
      title: optional(preview['title']),
      artist: optional(preview['artist']),
      album: optional(preview['album']),
      codecs: [
        for (final codec in preview['codecs'] as List<dynamic>? ?? const [])
          codec as String,
      ],
    ),
    'archive' => FilePreview.archive(
      entries: [
        for (final entry in preview['entries'] as List<dynamic>)
          entry as String,
      ],
      isTruncated: preview['isTruncated'] as bool? ?? false,
    ),
    'image' => FilePreview.image(path: inside(preview['file'])),
    _ => FilePreview.metadata(
      name: name,
      size: stat.size,
      modified: stat.modified,
    ),
  };
}

/// Reads a prefix of [file] and returns a text or binary preview. Files with an
/// unknown extension are sniffed, so an extensionless `README` still previews.
Future<FilePreview> _readTextOrBinary(
  File file, {
  required String name,
  required int size,
  required DateTime modified,
}) async {
  final sniff = await _readPrefix(file, _sniffByteLimit);
  if (sniff.isEmpty) {
    return FilePreview.metadata(name: name, size: size, modified: modified);
  }
  if (_looksBinary(sniff)) {
    return FilePreview.binary(
      hexDump: _hexDump(sniff.take(_hexDumpByteLimit).toList()),
      size: size,
    );
  }
  final bytes = size > sniff.length
      ? await _readPrefix(file, textPreviewByteLimit)
      : sniff;
  return FilePreview.text(
    content: utf8.decode(bytes, allowMalformed: true),
    isTruncated: size > bytes.length,
  );
}

/// Reads at most [limit] bytes from the start of [file].
Future<List<int>> _readPrefix(File file, int limit) async {
  final bytes = <int>[];
  await file.openRead(0, limit).forEach(bytes.addAll);
  return bytes;
}

/// Whether [bytes] look like a non-text file (a NUL byte in the sample).
bool _looksBinary(List<int> bytes) {
  final sample = bytes.length > 512 ? bytes.sublist(0, 512) : bytes;
  return sample.contains(0);
}

/// Formats [bytes] as a 16-column hex dump.
String _hexDump(List<int> bytes) {
  final buffer = StringBuffer();
  for (var offset = 0; offset < bytes.length; offset += 16) {
    final end = offset + 16 <= bytes.length ? offset + 16 : bytes.length;
    final row = bytes.sublist(offset, end);
    buffer.writeln(
      row.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(' '),
    );
  }
  return buffer.toString().trimRight();
}

/// The lower-case extension of [name], or an empty string.
String _extensionOf(String name) {
  final dotIndex = name.lastIndexOf('.');
  if (dotIndex <= 0 || dotIndex == name.length - 1) {
    return '';
  }
  return name.substring(dotIndex + 1).toLowerCase();
}
