import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_preview/model/file_preview.dart';
import 'package:shell/file_preview/model/preview_tools.dart';
import 'package:shell/file_preview/provider/file_preview.dart';

bool _has(String tool) =>
    Process.runSync('sh', ['-c', 'command -v $tool']).exitCode == 0;

/// A one-page PDF, its cross-reference table left for the reader to rebuild.
const _pdf =
    '%PDF-1.4\n'
    '1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n'
    '2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n'
    '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] >> endobj\n'
    'trailer << /Root 1 0 R >>\n'
    '%%EOF\n';

void main() {
  late Directory tempDirectory;
  late Directory cacheDirectory;
  late ProviderContainer container;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('file_preview_test');
    // Never the user's cache.
    cacheDirectory = await Directory.systemTemp.createTemp('preview_cache');
    container = ProviderContainer(
      overrides: [
        previewCacheProvider.overrideWithValue(
          PreviewCache(cacheDirectory.path),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await tempDirectory.delete(recursive: true);
    await cacheDirectory.delete(recursive: true);
  });

  Future<void> ffmpeg(List<String> arguments) async {
    final result = await Process.run('ffmpeg', [
      '-v',
      'error',
      '-nostdin',
      '-y',
      ...arguments,
    ], workingDirectory: tempDirectory.path);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  /// The preview of [path] in [from], watched while it is made: an
  /// unwatched preview is dropped, and its tools stopped.
  Future<FilePreview> previewAt(String path, {ProviderContainer? from}) async {
    final provider = filePreviewProvider(DirectoryPath(path));
    final subscription = (from ?? container).listen(provider, (_, _) {});
    try {
      return await (from ?? container).read(provider.future);
    } finally {
      subscription.close();
    }
  }

  Future<FilePreview> previewOf(String name) =>
      previewAt('${tempDirectory.path}/$name');

  test('previews a text file', () async {
    await File('${tempDirectory.path}/notes.txt').writeAsString('hello world');
    final preview = await previewOf('notes.txt');
    expect(preview, isA<TextFilePreview>());
    expect((preview as TextFilePreview).content, 'hello world');
    expect(preview.isTruncated, isFalse);
  });

  test('returns an image preview for a known image extension', () async {
    await File(
      '${tempDirectory.path}/photo.png',
    ).writeAsBytes([0x89, 0x50, 0x4e, 0x47]);
    expect(await previewOf('photo.png'), isA<ImageFilePreview>());
  });

  test('returns an svg preview for svg', () async {
    await File('${tempDirectory.path}/icon.svg').writeAsString('<svg></svg>');
    expect(await previewOf('icon.svg'), isA<SvgFilePreview>());
  });

  test('sniffs an extensionless text file', () async {
    await File('${tempDirectory.path}/README').writeAsString('readme');
    expect(await previewOf('README'), isA<TextFilePreview>());
  });

  test('returns a binary preview for a file with NUL bytes', () async {
    await File('${tempDirectory.path}/blob').writeAsBytes([0, 1, 2, 3]);
    final preview = await previewOf('blob');
    expect(preview, isA<BinaryFilePreview>());
    expect((preview as BinaryFilePreview).size, 4);
  });

  test('summarises a directory', () async {
    await Directory('${tempDirectory.path}/sub').create();
    await File('${tempDirectory.path}/sub/a.txt').writeAsString('a');
    final preview = await container.read(
      filePreviewProvider(DirectoryPath('${tempDirectory.path}/sub')).future,
    );
    expect(preview, isA<DirectoryFilePreview>());
    expect((preview as DirectoryFilePreview).entryCount, 1);
  });

  test('errors on a missing path', () async {
    final preview = await container.read(
      filePreviewProvider(
        DirectoryPath('${tempDirectory.path}/missing'),
      ).future,
    );
    expect(preview, isA<ErrorFilePreview>());
  });
  test("renders a PDF's pages, once", () async {
    await File('${tempDirectory.path}/paper.pdf').writeAsString(_pdf);
    final preview = await previewOf('paper.pdf');
    expect(preview, isA<DocumentFilePreview>());
    final document = preview as DocumentFilePreview;
    expect(document.pageCount, 1);
    expect(document.pages, hasLength(1));
    expect(document.pages.single, startsWith(cacheDirectory.path));
    expect(File(document.pages.single).existsSync(), isTrue);

    // Read again by another container: the cache answers.
    final cached = ProviderContainer(
      overrides: [
        previewCacheProvider.overrideWithValue(
          PreviewCache(cacheDirectory.path),
        ),
      ],
    );
    addTearDown(cached.dispose);
    final again = await cached.read(
      filePreviewProvider(
        DirectoryPath('${tempDirectory.path}/paper.pdf'),
      ).future,
    );
    expect((again as DocumentFilePreview).pages, document.pages);
    expect(
      cacheDirectory.listSync().where(
        (entity) => !entity.path.split('/').last.startsWith('.'),
      ),
      hasLength(1),
    );
  }, skip: !_has('pdftoppm') || !_has('pdfinfo'));

  test(
    'renders an office document through LibreOffice',
    () async {
      await File(
        '${tempDirectory.path}/letter.rtf',
      ).writeAsString(r'{\rtf1\ansi Hello}');
      final preview = await previewOf('letter.rtf') as DocumentFilePreview;
      expect(preview.pageCount, 1);
      expect(preview.pages, hasLength(1));
      // LibreOffice's profile is the cache's, not the user's.
      expect(Directory('${cacheDirectory.path}/.soffice').existsSync(), isTrue);
    },
    skip: !_has('soffice') || !_has('pdftoppm'),
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('names the tool to install when it is missing', () async {
    container.dispose();
    container = ProviderContainer(
      overrides: [
        previewCacheProvider.overrideWithValue(
          PreviewCache(cacheDirectory.path),
        ),
        previewJobFactoryProvider.overrideWithValue(
          () => PreviewJob(resolve: (tool) => 'veshell-missing-$tool'),
        ),
      ],
    );
    await File('${tempDirectory.path}/paper.pdf').writeAsString(_pdf);
    await File('${tempDirectory.path}/clip.mp4').writeAsBytes([0, 0, 0]);
    final pdf = await previewOf('paper.pdf');
    expect((pdf as MetadataFilePreview).missingTool, 'poppler');
    final video = await previewOf('clip.mp4');
    expect((video as MetadataFilePreview).missingTool, 'ffmpeg');
    // Nothing half made is left in the cache.
    expect(cacheDirectory.listSync(), isEmpty);
  });

  test('gives a video its poster frame and details', () async {
    await ffmpeg([
      '-f',
      'lavfi',
      '-i',
      'testsrc=duration=2:size=64x48:rate=10',
      '-pix_fmt',
      'yuv420p',
      'clip.mkv',
    ]);
    final preview = await previewOf('clip.mkv');
    expect(preview, isA<MediaFilePreview>());
    final media = preview as MediaFilePreview;
    expect(media.isVideo, isTrue);
    expect((media.width, media.height), (64, 48));
    expect(media.duration, greaterThan(const Duration(seconds: 1)));
    expect(File(media.poster!).existsSync(), isTrue);
  }, skip: !_has('ffmpeg') || !_has('ffprobe'));

  test('gives an audio file its tags, without a poster', () async {
    await ffmpeg([
      '-f',
      'lavfi',
      '-i',
      'sine=duration=1',
      '-metadata',
      'title=Song',
      '-metadata',
      'artist=Band',
      'song.flac',
    ]);
    final media = await previewOf('song.flac') as MediaFilePreview;
    expect(media.isVideo, isFalse);
    expect(media.title, 'Song');
    expect(media.artist, 'Band');
    expect(media.codecs, ['flac']);
    expect(media.poster, isNull);
  }, skip: !_has('ffmpeg') || !_has('ffprobe'));

  test('converts an image Flutter cannot decode', () async {
    await ffmpeg([
      '-f',
      'lavfi',
      '-i',
      'testsrc=size=32x32',
      '-frames:v',
      '1',
      'scan.tiff',
    ]);
    final preview = await previewOf('scan.tiff') as ImageFilePreview;
    expect(preview.path, startsWith(cacheDirectory.path));
    expect(preview.path, endsWith('scan.tiff.png'));
    expect(File(preview.path).existsSync(), isTrue);
  }, skip: !_has('ffmpeg'));

  test('lists an archive', () async {
    await Directory(
      '${tempDirectory.path}/content/sub',
    ).create(recursive: true);
    await File('${tempDirectory.path}/content/sub/a.txt').writeAsString('a');
    final result = await Process.run('bsdtar', [
      '-cf',
      'bundle.tar.gz',
      '-z',
      'content',
    ], workingDirectory: tempDirectory.path);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final preview = await previewOf('bundle.tar.gz') as ArchiveFilePreview;
    expect(preview.entries, ['content/', 'content/sub/', 'content/sub/a.txt']);
    expect(preview.isTruncated, isFalse);
  }, skip: !_has('bsdtar'));

  test('a damaged file falls back to its details', () async {
    await File('${tempDirectory.path}/broken.zip').writeAsString('not a zip');
    final preview = await previewOf('broken.zip');
    expect(preview, isA<MetadataFilePreview>());
  }, skip: !_has('bsdtar'));

  test('previews a font in itself', () async {
    await File('${tempDirectory.path}/face.ttf').writeAsBytes([0, 1, 0, 0]);
    final preview = await previewOf('face.ttf') as FontFilePreview;
    expect(preview.name, 'face.ttf');
  });

  test('a cancelled preview stops its tool', () async {
    final job = PreviewJob();
    final stopwatch = Stopwatch()..start();
    final run = job.run(
      'sleep',
      ['30'],
      package: 'coreutils',
      timeout: const Duration(seconds: 60),
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    job.cancel();
    await expectLater(run, throwsA(isA<PreviewToolFailed>()));
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a tool past its time is stopped', () async {
    final job = PreviewJob();
    await expectLater(
      job.run(
        'sleep',
        ['30'],
        package: 'coreutils',
        timeout: const Duration(milliseconds: 300),
      ),
      throwsA(isA<PreviewToolFailed>()),
    );
  });
}
