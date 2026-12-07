import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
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

/// Images Flutter cannot decode, converted to PNG by `ffmpeg`.
const _convertedImageExtensions = {
  'tif',
  'tiff',
  'avif',
  'heic',
  'heif',
  'jxl',
  'tga',
};

const _pdfExtensions = {'pdf'};

/// Office documents, converted to PDF by LibreOffice.
const _officeExtensions = {
  'odt',
  'ods',
  'odp',
  'odg',
  'doc',
  'docx',
  'rtf',
  'xls',
  'xlsx',
  'ppt',
  'pptx',
};

const _videoExtensions = {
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
};

const _audioExtensions = {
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
};

const _archiveExtensions = {
  'zip',
  'jar',
  'apk',
  '7z',
  'rar',
  'tar',
  'tgz',
  'tbz',
  'tbz2',
  'txz',
  'tzst',
  'iso',
  'cpio',
};

/// Compressed tarballs, named by a double extension.
const _tarballSuffixes = {'.tar.gz', '.tar.bz2', '.tar.xz', '.tar.zst'};

const _fontExtensions = {'ttf', 'otf'};

/// Pages of a document rendered for its preview.
const documentPreviewPageLimit = 8;

/// Entries of an archive listed in its preview.
const archivePreviewEntryLimit = 1000;

/// The long side, in pixels, of the images the tools render.
const _renderedImageSize = 1200;

/// Where previews keep what the tools make: `$XDG_CACHE_HOME/veshell/preview`.
@Riverpod(keepAlive: true)
PreviewCache previewCache(Ref ref) {
  final environment = Platform.environment;
  final cacheHome = switch (environment['XDG_CACHE_HOME']) {
    final String path when path.isNotEmpty && p.isAbsolute(path) => path,
    _ => p.join(environment['HOME'] ?? '/', '.cache'),
  };
  return PreviewCache(p.join(cacheHome, 'veshell', 'preview'));
}

/// Makes the [PreviewJob] of one preview: tests resolve tools differently.
@Riverpod(keepAlive: true)
PreviewJob Function() previewJobFactory(Ref ref) => PreviewJob.new;

/// Builds the preview for [path]. The result is cached by the provider while
/// the selection stays on this path.
@riverpod
Future<FilePreview> filePreview(Ref ref, DirectoryPath path) async {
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
    return FilePreview.error(
      message: ref.read(shellLocalizationsProvider).fileNotFound(path.path),
    );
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
    return FilePreview.svg(path: path.path);
  }
  if (_rasterImageExtensions.contains(extension)) {
    return FilePreview.image(path: path.path);
  }
  if (_fontExtensions.contains(extension)) {
    return FilePreview.font(path: path.path, name: name);
  }

  final recipe = _recipeOf(name, extension);
  if (recipe != null) {
    final job = ref.read(previewJobFactoryProvider)();
    ref.onDispose(job.cancel);
    final cache = ref.read(previewCacheProvider);
    try {
      return await recipe(job, cache, path.path, name, stat);
    } on MissingPreviewTool catch (missing) {
      return FilePreview.metadata(
        name: name,
        size: stat.size,
        modified: stat.modified,
        missingTool: missing.package,
      );
    } on Exception {
      // The tool could not read it: a damaged or unsupported file.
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

typedef _Recipe =
    Future<FilePreview> Function(
      PreviewJob job,
      PreviewCache cache,
      String path,
      String name,
      FileStat stat,
    );

/// How a file of this [name] and [extension] is previewed by a tool, if one
/// is.
_Recipe? _recipeOf(String name, String extension) {
  final lowerName = name.toLowerCase();
  if (_pdfExtensions.contains(extension)) {
    return _pdfPreview;
  }
  if (_officeExtensions.contains(extension)) {
    return _officePreview;
  }
  if (_videoExtensions.contains(extension) ||
      _audioExtensions.contains(extension)) {
    return _mediaPreview;
  }
  if (_convertedImageExtensions.contains(extension)) {
    return _convertedImagePreview;
  }
  if (_archiveExtensions.contains(extension) ||
      _tarballSuffixes.any(lowerName.endsWith)) {
    return _archivePreview;
  }
  return null;
}

const _poppler = 'poppler';
const _ffmpeg = 'ffmpeg';
const _libarchive = 'libarchive';
const _libreoffice = 'LibreOffice';

/// The file a recipe writes what it learnt into, beside its images.
const _infoFile = 'info.json';

Future<FilePreview> _pdfPreview(
  PreviewJob job,
  PreviewCache cache,
  String path,
  String name,
  FileStat stat,
) async {
  final directory = await cache.entry('pdf', path, stat, (directory) async {
    await _renderPdf(job, path, directory);
  });
  return await _documentIn(directory);
}

Future<FilePreview> _officePreview(
  PreviewJob job,
  PreviewCache cache,
  String path,
  String name,
  FileStat stat,
) async {
  // Its own profile: a LibreOffice the user has open is left alone.
  final profile = Uri.directory(p.join(cache.root, '.soffice')).toString();
  final directory = await cache.entry('office', path, stat, (directory) async {
    final converted = Directory(p.join(directory.path, 'converted'));
    await converted.create();
    await job.run(
      'soffice',
      [
        '-env:UserInstallation=$profile',
        '--headless',
        '--convert-to',
        'pdf',
        '--outdir',
        converted.path,
        path,
      ],
      package: _libreoffice,
      timeout: const Duration(seconds: 60),
    );
    final pdf = converted
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.pdf'))
        .firstOrNull;
    if (pdf == null) {
      throw const PreviewToolFailed('soffice', 0);
    }
    await _renderPdf(job, pdf.path, directory);
    await converted.delete(recursive: true);
  });
  return await _documentIn(directory);
}

/// Renders the first pages of the PDF at [path] into [directory], with its
/// page count.
Future<void> _renderPdf(
  PreviewJob job,
  String path,
  Directory directory,
) async {
  final info = await job.run(
    'pdfinfo',
    [path],
    package: _poppler,
    timeout: const Duration(seconds: 10),
  );
  final pageCount =
      int.tryParse(
        RegExp(
              r'^Pages:\s+(\d+)',
              multiLine: true,
            ).firstMatch(info)?.group(1) ??
            '',
      ) ??
      0;
  await job.run(
    'pdftoppm',
    [
      '-png',
      '-scale-to',
      '$_renderedImageSize',
      '-f',
      '1',
      '-l',
      '$documentPreviewPageLimit',
      path,
      p.join(directory.path, 'page'),
    ],
    package: _poppler,
    timeout: const Duration(seconds: 30),
  );
  await File(
    p.join(directory.path, _infoFile),
  ).writeAsString(jsonEncode({'pageCount': pageCount}));
}

Future<FilePreview> _documentIn(Directory directory) async {
  final info =
      jsonDecode(await File(p.join(directory.path, _infoFile)).readAsString())
          as Map<String, dynamic>;
  // `page-1.png`, or `page-01.png` past 9 pages: one width per document.
  final pages = [
    for (final entity in directory.listSync())
      if (entity is File && p.basename(entity.path).startsWith('page-'))
        entity.path,
  ]..sort();
  return FilePreview.document(
    pages: pages,
    pageCount: info['pageCount'] as int? ?? pages.length,
  );
}

Future<FilePreview> _mediaPreview(
  PreviewJob job,
  PreviewCache cache,
  String path,
  String name,
  FileStat stat,
) async {
  final directory = await cache.entry('media', path, stat, (directory) async {
    final probe = await job.run(
      'ffprobe',
      [
        '-v',
        'error',
        '-print_format',
        'json',
        '-show_format',
        '-show_streams',
        path,
      ],
      package: _ffmpeg,
      timeout: const Duration(seconds: 10),
    );
    final info = jsonDecode(probe) as Map<String, dynamic>;
    final streams = (info['streams'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();
    final video = streams
        .where((stream) => stream['codec_type'] == 'video' && !_isCover(stream))
        .firstOrNull;
    final cover = streams.where(_isCover).firstOrNull;
    final duration = double.tryParse(
      '${(info['format'] as Map<String, dynamic>?)?['duration']}',
    );
    final poster = p.join(directory.path, 'poster.png');
    try {
      if (video != null) {
        // A tenth in: past a black first frame or a fade-in.
        final at = duration == null ? 0.0 : duration / 10;
        await _ffmpegFrame(job, poster, [
          '-ss',
          at.toStringAsFixed(3),
          '-i',
          path,
          '-map',
          '0:${video['index']}',
        ]);
      } else if (cover != null) {
        await _ffmpegFrame(job, poster, [
          '-i',
          path,
          '-map',
          '0:${cover['index']}',
        ]);
      }
    } on PreviewToolFailed {
      // Details without a picture: still worth showing.
    }
    await File(p.join(directory.path, _infoFile)).writeAsString(probe);
  });

  final info =
      jsonDecode(await File(p.join(directory.path, _infoFile)).readAsString())
          as Map<String, dynamic>;
  final format = info['format'] as Map<String, dynamic>? ?? const {};
  final streams = (info['streams'] as List<dynamic>? ?? const [])
      .cast<Map<String, dynamic>>();
  final video = streams
      .where((stream) => stream['codec_type'] == 'video' && !_isCover(stream))
      .firstOrNull;
  final tags = <String, String>{
    for (final source in [
      format['tags'],
      for (final stream in streams) stream['tags'],
    ])
      if (source is Map<String, dynamic>)
        for (final MapEntry(:key, :value) in source.entries)
          key.toLowerCase(): '$value',
  };
  final seconds = double.tryParse('${format['duration']}');
  final poster = File(p.join(directory.path, 'poster.png'));
  return FilePreview.media(
    name: name,
    isVideo: video != null,
    poster: poster.existsSync() ? poster.path : null,
    duration: seconds == null
        ? null
        : Duration(microseconds: (seconds * 1e6).round()),
    width: video?['width'] as int?,
    height: video?['height'] as int?,
    title: _nonEmpty(tags['title']),
    artist: _nonEmpty(tags['artist'] ?? tags['album_artist']),
    album: _nonEmpty(tags['album']),
    codecs: {
      for (final stream in streams)
        if (!_isCover(stream) &&
            (stream['codec_type'] == 'video' ||
                stream['codec_type'] == 'audio'))
          if (stream['codec_name'] case final String codec) codec,
    }.toList(),
  );
}

/// Whether [stream] is an audio file's embedded cover picture.
bool _isCover(Map<String, dynamic> stream) =>
    stream['codec_type'] == 'video' &&
    (stream['disposition'] as Map<String, dynamic>?)?['attached_pic'] == 1;

String? _nonEmpty(String? value) =>
    value == null || value.trim().isEmpty ? null : value.trim();

/// Fits a frame within the rendered image size, never enlarging it.
const _scaleFilter =
    "scale='min($_renderedImageSize,iw)':'min($_renderedImageSize,ih)'"
    ':force_original_aspect_ratio=decrease';

/// Writes one frame, picked by [input], to [output] as a PNG no larger than
/// the rendered image size.
Future<void> _ffmpegFrame(PreviewJob job, String output, List<String> input) =>
    job.run(
      'ffmpeg',
      [
        '-v',
        'error',
        '-nostdin',
        '-y',
        ...input,
        '-frames:v',
        '1',
        '-vf',
        _scaleFilter,
        output,
      ],
      package: _ffmpeg,
      timeout: const Duration(seconds: 20),
    );

Future<FilePreview> _convertedImagePreview(
  PreviewJob job,
  PreviewCache cache,
  String path,
  String name,
  FileStat stat,
) async {
  final directory = await cache.entry('image', path, stat, (directory) async {
    await _ffmpegFrame(job, p.join(directory.path, '$name.png'), ['-i', path]);
  });
  return FilePreview.image(path: p.join(directory.path, '$name.png'));
}

Future<FilePreview> _archivePreview(
  PreviewJob job,
  PreviewCache cache,
  String path,
  String name,
  FileStat stat,
) async {
  final entries = <String>[];
  var isTruncated = false;
  await job.lines(
    'bsdtar',
    ['-tf', path],
    package: _libarchive,
    timeout: const Duration(seconds: 10),
    onLine: (line) {
      if (line.isEmpty) {
        return true;
      }
      if (entries.length == archivePreviewEntryLimit) {
        isTruncated = true;
        return false;
      }
      entries.add(line);
      return true;
    },
  );
  return FilePreview.archive(entries: entries, isTruncated: isTruncated);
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
