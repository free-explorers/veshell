import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shell/window/widget/tile_content.dart';

/// Builds [useTileContent] with each of `steps` in turn, in one widget, and
/// gives what it returned at each.
typedef _Step = ({
  bool hasWindow,
  bool nativeOpen,
  bool waitsForWindow,
  bool starting,
});

Future<List<TileContent>> _play(WidgetTester tester, List<_Step> steps) async {
  final results = <TileContent>[];
  for (final step in steps) {
    await tester.pumpWidget(
      HookBuilder(
        builder: (context) {
          results.add(
            useTileContent(
              hasWindow: step.hasWindow,
              nativeOpen: step.nativeOpen,
              waitsForWindow: step.waitsForWindow,
              starting: step.starting,
            ),
          );
          return const SizedBox();
        },
      ),
    );
  }
  return results;
}

const _Step _closed = (
  hasWindow: false,
  nativeOpen: false,
  waitsForWindow: false,
  starting: false,
);

void main() {
  testWidgets('a client tile opens its window through the card', (
    tester,
  ) async {
    final shown = await _play(tester, [
      _closed,
      (
        hasWindow: true,
        nativeOpen: false,
        waitsForWindow: false,
        starting: false,
      ),
    ]);

    expect(shown.map((content) => content.shows), [
      TileShows.placeholder,
      TileShows.window,
    ]);
    expect(shown.last.crossFades, isFalse);
  });

  testWidgets('a launch shown full tile fades out over its window', (
    tester,
  ) async {
    final shown = await _play(tester, [
      (
        hasWindow: false,
        nativeOpen: false,
        waitsForWindow: false,
        starting: true,
      ),
      // The tile stops starting once its window has shown.
      (
        hasWindow: true,
        nativeOpen: false,
        waitsForWindow: false,
        starting: false,
      ),
    ]);

    expect(shown.last.shows, TileShows.window);
    expect(shown.last.crossFades, isTrue);
  });

  testWidgets('a page the launcher opens shows itself loading, not a card to '
      'resume', (tester) async {
    final shown = await _play(tester, [
      (
        hasWindow: false,
        nativeOpen: true,
        waitsForWindow: true,
        starting: true,
      ),
      (
        hasWindow: true,
        nativeOpen: true,
        waitsForWindow: true,
        starting: false,
      ),
      _closed,
      // Resumed: its card stays until the window comes.
      (
        hasWindow: false,
        nativeOpen: true,
        waitsForWindow: true,
        starting: false,
      ),
    ]);

    expect(shown.map((content) => content.shows), [
      TileShows.application,
      TileShows.window,
      TileShows.placeholder,
      TileShows.placeholder,
    ]);
    expect(shown[1].crossFades, isTrue);
  });

  testWidgets('a native application opens on its content', (tester) async {
    final shown = await _play(tester, [
      _closed,
      (
        hasWindow: false,
        nativeOpen: true,
        waitsForWindow: false,
        starting: false,
      ),
    ]);

    expect(shown.last.shows, TileShows.application);
    expect(shown.last.showsApplication, isTrue);
    expect(shown.last.crossFades, isFalse);
  });

  testWidgets('content that opens a window of its own stays, then fades out '
      'over it', (tester) async {
    final shown = await _play(tester, [
      // A new page.
      (
        hasWindow: false,
        nativeOpen: true,
        waitsForWindow: false,
        starting: false,
      ),
      // An address typed there: its window is on its way.
      (
        hasWindow: false,
        nativeOpen: true,
        waitsForWindow: true,
        starting: false,
      ),
      (
        hasWindow: true,
        nativeOpen: true,
        waitsForWindow: true,
        starting: false,
      ),
    ]);

    expect(shown.map((content) => content.shows), [
      TileShows.application,
      TileShows.application,
      TileShows.window,
    ]);
    expect(shown.map((content) => content.contentHidden), everyElement(false));
    // The switcher never sees the application leave.
    expect(
      shown.map((content) => content.showsApplication),
      everyElement(true),
    );
    expect(shown.last.crossFades, isTrue);
  });

  testWidgets('a window of its own resumed from the card opens through it', (
    tester,
  ) async {
    final shown = await _play(tester, [
      _closed,
      // Resumed: the content is built unseen to open the window.
      (
        hasWindow: false,
        nativeOpen: true,
        waitsForWindow: true,
        starting: false,
      ),
      (
        hasWindow: true,
        nativeOpen: true,
        waitsForWindow: true,
        starting: false,
      ),
    ]);

    expect(shown[1].shows, TileShows.placeholder);
    expect(shown[1].contentHidden, isTrue);
    expect(shown[1].showsApplication, isFalse);
    expect(shown.last.shows, TileShows.window);
    expect(shown.last.crossFades, isFalse);
  });
}
