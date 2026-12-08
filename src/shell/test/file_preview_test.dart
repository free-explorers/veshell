import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_preview/model/file_preview.dart';
import 'package:shell/file_preview/model/preview_tools.dart';
import 'package:shell/file_preview/provider/file_preview.dart';

/// A stand-in for `veshell preview`: a shell script run with the kind, the
/// file and the output directory as `$1`, `$2` and `$3`, which counts its
/// runs in [runs].
List<String> _helper(String script, {required File runs}) => [
  '/bin/sh',
  '-c',
  'echo run >> "${runs.path}"; kind="\$1"; file="\$2"; out="\$3"; $script',
  'veshell-preview',
];

/// A small SVG the compiler takes.
const _svg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
    '<path d="M0 0h10v10H0z"/></svg>';

/// An SVG the compiler rejects: its XML does not close.
const _brokenSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><path d="';

void main() {
  late Directory tempDirectory;
  late Directory cacheDirectory;
  late ProviderContainer container;

  File runs() => File('${cacheDirectory.path}.runs');

  ProviderContainer containerWith({required String helper}) =>
      ProviderContainer(
        overrides: [
          previewCacheProvider.overrideWithValue(
            PreviewCache(cacheDirectory.path),
          ),
          previewHelperCommandProvider.overrideWithValue(
            _helper(helper, runs: runs()),
          ),
        ],
      );

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('file_preview_test');
    // Never the user's cache.
    cacheDirectory = await Directory.systemTemp.createTemp('preview_cache');
    container = containerWith(helper: 'exit 1');
  });

  tearDown(() async {
    container.dispose();
    await tempDirectory.delete(recursive: true);
    await cacheDirectory.delete(recursive: true);
    if (runs().existsSync()) {
      runs().deleteSync();
    }
  });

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

  /// Previews [name] in a container whose helper runs [helper].
  Future<FilePreview> helped(String name, String helper) {
    container.dispose();
    container = containerWith(helper: helper);
    return previewOf(name);
  }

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
    await File('${tempDirectory.path}/icon.svg').writeAsString(_svg);
    expect(await previewOf('icon.svg'), isA<SvgFilePreview>());
  });

  test(
    'an SVG the compiler rejects is an error, not a broken picture',
    () async {
      await File('${tempDirectory.path}/broken.svg').writeAsString(_brokenSvg);
      final preview = await previewOf('broken.svg');
      expect(preview, isA<ErrorFilePreview>());
    },
  );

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
    final preview = await previewAt('${tempDirectory.path}/sub');
    expect(preview, isA<DirectoryFilePreview>());
    expect((preview as DirectoryFilePreview).entryCount, 1);
  });

  test('errors on a missing path', () async {
    final preview = await previewOf('missing');
    expect(preview, isA<ErrorFilePreview>());
  });

  test("shows a PDF's pages, made once", () async {
    await File('${tempDirectory.path}/paper.pdf').writeAsString('%PDF');
    const helper = r'''
      [ "$kind" = pdf ] || exit 2
      printf png > "$out/page-01.png"
      printf '{"kind":"pages","pages":["page-01.png"],"pageCount":13}' > "$out/preview.json"
    ''';
    final preview = await helped('paper.pdf', helper) as DocumentFilePreview;
    expect(preview.pageCount, 13);
    expect(
      preview.pages.single,
      matches(
        RegExp(
          '^${RegExp.escape(cacheDirectory.path)}/[0-9a-f]{16}/page-01.png\$',
        ),
      ),
    );
    expect(File(preview.pages.single).existsSync(), isTrue);

    // Read again by another container: the cache answers, the helper is not
    // run again.
    final cached = containerWith(helper: 'exit 1');
    addTearDown(cached.dispose);
    final again = await previewAt(
      '${tempDirectory.path}/paper.pdf',
      from: cached,
    );
    expect((again as DocumentFilePreview).pages, preview.pages);
    expect(runs().readAsLinesSync(), hasLength(1));
  });

  test("shows a PDF's first page while the next are rendered", () async {
    await File('${tempDirectory.path}/long.pdf').writeAsString('%PDF');
    final go = File('${tempDirectory.path}/go');
    final helper =
        '''
      printf png > "\$out/page-01.png"
      echo '{"page":"page-01.png","pageCount":40}'
      while [ ! -e "${go.path}" ]; do sleep 0.02; done
      printf png > "\$out/page-02.png"
      echo '{"page":"page-02.png","pageCount":40}'
      printf '{"kind":"pages","pages":["page-01.png","page-02.png"],"pageCount":40}' > "\$out/preview.json"
    ''';
    container.dispose();
    container = containerWith(helper: helper);
    final steps = <DocumentFilePreview>[];
    final subscription = container.listen(
      filePreviewProvider(DirectoryPath('${tempDirectory.path}/long.pdf')),
      (_, next) => steps.add(next.requireValue as DocumentFilePreview),
    );
    addTearDown(subscription.close);
    Future<void> until(bool Function() condition) async {
      while (!condition()) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    // The first page shows while the helper is still running.
    await until(() => steps.isNotEmpty);
    expect(steps.single.pageCount, 40);
    expect(File(steps.single.pages.single).existsSync(), isTrue);
    expect(go.existsSync(), isFalse);

    go.createSync();
    await until(
      () =>
          steps.last.pages.length == 2 &&
          !steps.last.pages.first.contains('/.'),
    );
    // The last step is the published entry, not the staging directory.
    expect(steps.last.pages.every((page) => File(page).existsSync()), isTrue);
    expect(steps.last.pages.first, isNot(steps.first.pages.single));
  });

  test('shows an office document as Markdown', () async {
    await File('${tempDirectory.path}/letter.odt').writeAsString('odt');
    const helper = r'''
      [ "$kind" = document ] || exit 2
      printf '# Letter' > "$out/document.md"
      printf '{"kind":"markdown","file":"document.md","isTruncated":true}' > "$out/preview.json"
    ''';
    final preview = await helped('letter.odt', helper) as MarkdownFilePreview;
    expect(preview.content, '# Letter');
    expect(preview.isTruncated, isTrue);
  });

  test('renders a Markdown file without the helper', () async {
    await File('${tempDirectory.path}/README.md').writeAsString('# Title');
    final preview = await previewOf('README.md') as MarkdownFilePreview;
    expect(preview.content, '# Title');
    expect(runs().existsSync(), isFalse);
  });

  test('gives a video its poster and details, to play it', () async {
    await File('${tempDirectory.path}/clip.mkv').writeAsString('mkv');
    const helper = r'''
      [ "$kind" = video ] || exit 2
      printf png > "$out/poster.png"
      printf '{"kind":"media","isVideo":true,"poster":"poster.png","durationMs":65000,"width":1920,"height":1080,"title":null,"artist":null,"album":null,"codecs":["H.264"]}' > "$out/preview.json"
    ''';
    final media = await helped('clip.mkv', helper) as MediaFilePreview;
    expect(media.path, '${tempDirectory.path}/clip.mkv');
    expect(media.isVideo, isTrue);
    expect(media.duration, const Duration(seconds: 65));
    expect((media.width, media.height), (1920, 1080));
    expect(media.codecs, ['H.264']);
    expect(media.poster, endsWith('/poster.png'));
  });

  test('gives an audio file its tags', () async {
    await File('${tempDirectory.path}/song.flac').writeAsString('flac');
    const helper = r'''
      [ "$kind" = audio ] || exit 2
      printf '{"kind":"media","isVideo":false,"poster":null,"durationMs":1000,"title":"Song","artist":"Band","album":null,"codecs":["flac"]}' > "$out/preview.json"
    ''';
    final media = await helped('song.flac', helper) as MediaFilePreview;
    expect(media.isVideo, isFalse);
    expect((media.title, media.artist, media.album), ('Song', 'Band', null));
    expect(media.poster, isNull);
  });

  test('lists an archive, compound extensions included', () async {
    await File('${tempDirectory.path}/bundle.tar.zst').writeAsString('zst');
    const helper = r'''
      [ "$kind" = archive ] || exit 2
      printf '{"kind":"archive","entries":["docs/","docs/a.txt"],"isTruncated":false}' > "$out/preview.json"
    ''';
    final preview =
        await helped('bundle.tar.zst', helper) as ArchiveFilePreview;
    expect(preview.entries, ['docs/', 'docs/a.txt']);
  });

  test('shows an image Flutter cannot decode, converted', () async {
    await File('${tempDirectory.path}/scan.tiff').writeAsString('tiff');
    const helper = r'''
      [ "$kind" = image ] || exit 2
      printf png > "$out/image.png"
      printf '{"kind":"image","file":"image.png"}' > "$out/preview.json"
    ''';
    final preview = await helped('scan.tiff', helper) as ImageFilePreview;
    expect(preview.path, startsWith(cacheDirectory.path));
    expect(preview.path, endsWith('/image.png'));
  });

  test('a file the helper cannot read shows its details', () async {
    await File('${tempDirectory.path}/broken.docx').writeAsString('broken');
    final preview = await helped('broken.docx', 'exit 1');
    expect(preview, isA<MetadataFilePreview>());
    // Nothing half made is left in the cache.
    expect(cacheDirectory.listSync(), isEmpty);
  });

  test('a document without text shows its details', () async {
    await File('${tempDirectory.path}/empty.docx').writeAsString('empty');
    final preview = await helped(
      'empty.docx',
      r'''printf '{"kind":"nothing"}' > "$out/preview.json"''',
    );
    expect(preview, isA<MetadataFilePreview>());
  });

  test('previews a font in itself', () async {
    await File('${tempDirectory.path}/face.ttf').writeAsBytes([0, 1, 0, 0]);
    final preview = await previewOf('face.ttf') as FontFilePreview;
    expect(preview.name, 'face.ttf');
  });

  group('thumbnails', () {
    Future<FileThumbnail?> thumbnailOf(String name) async {
      final provider = fileThumbnailProvider(
        DirectoryPath('${tempDirectory.path}/$name'),
      );
      final subscription = container.listen(provider, (_, _) {});
      try {
        return await container.read(provider.future);
      } finally {
        subscription.close();
      }
    }

    test('an image is its own', () async {
      await File('${tempDirectory.path}/photo.jpg').writeAsString('jpg');
      final thumbnail = await thumbnailOf('photo.jpg') as ImageFileThumbnail;
      expect(thumbnail.path, '${tempDirectory.path}/photo.jpg');
      expect(thumbnail.isPage, isFalse);
      expect(runs().existsSync(), isFalse);
    });

    test("a PDF's is its first page, made once", () async {
      container.dispose();
      container = containerWith(
        helper: r'''
          [ "$kind" = thumbnail-pdf ] || exit 2
          printf png > "$out/thumbnail.png"
          printf '{"kind":"image","file":"thumbnail.png"}' > "$out/preview.json"
        ''',
      );
      await File('${tempDirectory.path}/paper.pdf').writeAsString('%PDF');
      final thumbnail = await thumbnailOf('paper.pdf') as ImageFileThumbnail;
      expect(thumbnail.path, startsWith(cacheDirectory.path));
      expect(thumbnail.path, endsWith('/thumbnail.png'));
      expect(thumbnail.isPage, isTrue);
      // Not the preview's entry: a thumbnail is cached apart.
      expect(cacheDirectory.listSync(), hasLength(1));
      container.invalidate(fileThumbnailProvider);
      await thumbnailOf('paper.pdf');
      expect(runs().readAsLinesSync(), hasLength(1));
    });

    test('an SVG is drawn, unless the compiler rejects it', () async {
      await File('${tempDirectory.path}/icon.svg').writeAsString(_svg);
      await File('${tempDirectory.path}/broken.svg').writeAsString(_brokenSvg);
      expect(await thumbnailOf('icon.svg'), isA<SvgFileThumbnail>());
      expect(await thumbnailOf('broken.svg'), isNull);
    });

    test('one dropped while it is made fails nothing', () async {
      await File('${tempDirectory.path}/paper.pdf').writeAsString('%PDF');
      // Watched, then dropped at once, as a grid's tiles are when the folder
      // is entered: its stat and its helper finish after it is gone.
      container
          .listen(
            fileThumbnailProvider(
              DirectoryPath('${tempDirectory.path}/paper.pdf'),
            ),
            (_, _) {},
          )
          .close();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });

    test('a song without a cover, or a text, has none', () async {
      container.dispose();
      container = containerWith(
        helper: r'''printf '{"kind":"nothing"}' > "$out/preview.json"''',
      );
      await File('${tempDirectory.path}/song.flac').writeAsString('flac');
      await File('${tempDirectory.path}/notes.txt').writeAsString('notes');
      expect(await thumbnailOf('song.flac'), isNull);
      expect(await thumbnailOf('notes.txt'), isNull);
    });
  });

  test('a cancelled preview stops the helper', () async {
    final job = PreviewJob(['sleep']);
    final stopwatch = Stopwatch()..start();
    final run = job.run(['30'], timeout: const Duration(seconds: 60));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    job.cancel();
    await expectLater(run, throwsA(isA<PreviewToolFailed>()));
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a helper past its time is stopped', () async {
    final job = PreviewJob(['sleep']);
    await expectLater(
      job.run(['30'], timeout: const Duration(milliseconds: 300)),
      throwsA(isA<PreviewToolFailed>()),
    );
  });
}
