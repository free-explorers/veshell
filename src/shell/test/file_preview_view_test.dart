import 'package:flutter/services.dart';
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
        filePreviewProvider(_path).overrideWith((ref) => Stream.value(preview)),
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
  testWidgets('a video shows its title and details, then plays', (
    tester,
  ) async {
    final calls = <String>[];
    const channel = MethodChannel('platform', JSONMethodCodec());
    var playing = false;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      switch (call.method) {
        case 'media_player_open':
          return {'playerId': 7, 'textureId': 42};
        case 'media_player_command':
          playing = (call.arguments as Map)['command'] == 'play';
          return null;
        case 'media_player_state':
          return {
            'positionMs': 3000,
            'durationMs': 65000,
            'isPlaying': playing,
            'hasEnded': false,
            'width': 320,
            'height': 180,
          };
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await _pump(
      tester,
      const FilePreview.media(
        path: '/t/clip.mkv',
        name: 'clip.mkv',
        isVideo: true,
        duration: Duration(minutes: 1, seconds: 5),
        width: 1920,
        height: 1080,
        codecs: ['h264', 'aac'],
      ),
    );
    expect(find.text('clip.mkv'), findsOneWidget);
    expect(find.text('1920 × 1080 · h264 · aac'), findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);
    // Nothing is opened before it is played.
    expect(calls, isEmpty);

    await tester.tap(find.byTooltip('Play'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls.take(2), ['media_player_open', 'media_player_command']);
    // The frames take the poster's place, and the position moves.
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Texture && widget.textureId == 42,
      ),
      findsOneWidget,
    );
    expect(find.text('0:03'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);

    // The preview going (the selection moved on) closes the player.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(calls.last, 'media_player_close');
  });

  testWidgets('a document is rendered from Markdown', (tester) async {
    await _pump(
      tester,
      const FilePreview.markdown(
        content:
            '# Report\n\nSome **bold** text.\n\n- one\n- two\n\n'
            '| A | B |\n|---|---|\n| 1 | 2 |\n',
        isTruncated: true,
      ),
    );
    expect(find.text('Report'), findsOneWidget);
    expect(find.textContaining('bold', findRichText: true), findsOneWidget);
    expect(find.text('two'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Showing the start of the document'), findsOneWidget);
  });

  testWidgets('a song shows its tags', (tester) async {
    await _pump(
      tester,
      const FilePreview.media(
        path: '/t/song.flac',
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
    // The length, by the player's bar.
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
}
