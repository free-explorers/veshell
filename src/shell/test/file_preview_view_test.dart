import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_preview/model/file_preview.dart';
import 'package:shell/file_preview/provider/file_preview.dart';
import 'package:shell/file_preview/widget/file_preview_view.dart';
import 'package:shell/l10n/l10n.dart';

const _path = DirectoryPath('/t/file');

Future<void> _pump(WidgetTester tester, FilePreview preview) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        filePreviewProvider(_path).overrideWith((ref) async => preview),
      ],
      child: const MaterialApp(
        localizationsDelegates: shellLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: FilePreviewView(path: _path)),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('a video shows its title, details and length', (tester) async {
    await _pump(
      tester,
      const FilePreview.media(
        name: 'clip.mkv',
        isVideo: true,
        duration: Duration(minutes: 1, seconds: 5),
        width: 1920,
        height: 1080,
        codecs: ['h264', 'aac'],
      ),
    );
    expect(find.text('clip.mkv'), findsOneWidget);
    expect(find.text('1:05 · 1920 × 1080 · h264 · aac'), findsOneWidget);
  });

  testWidgets('a song shows its tags', (tester) async {
    await _pump(
      tester,
      const FilePreview.media(
        name: 'song.flac',
        isVideo: false,
        duration: Duration(hours: 1, minutes: 2, seconds: 3),
        title: 'Song',
        artist: 'Band',
        album: 'Record',
      ),
    );
    expect(find.text('Song'), findsOneWidget);
    expect(find.text('Band · Record'), findsOneWidget);
    expect(find.text('1:02:03'), findsOneWidget);
  });

  testWidgets('a document counts its pages', (tester) async {
    await _pump(tester, const FilePreview.document(pages: [], pageCount: 12));
    expect(find.text('12 pages'), findsOneWidget);
  });

  testWidgets('an archive lists its entries', (tester) async {
    await _pump(
      tester,
      const FilePreview.archive(
        entries: ['docs/', 'docs/a.txt'],
        isTruncated: false,
      ),
    );
    expect(find.text('2 items'), findsOneWidget);
    expect(find.text('docs/a.txt'), findsOneWidget);
  });

  testWidgets('a missing tool is named', (tester) async {
    await _pump(
      tester,
      FilePreview.metadata(
        name: 'paper.pdf',
        size: 10,
        modified: DateTime(2026),
        missingTool: 'poppler',
      ),
    );
    expect(find.text('Install poppler to preview this file'), findsOneWidget);
  });
}
