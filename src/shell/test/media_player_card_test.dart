import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/capture/provider/private_windows.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/media_player/widget/media_player_control.dart';
import 'package:shell/overview/helm/control_panel/media_player/widget/mpris_seek_bar.dart';
import 'package:shell/shared/mpris/model/mpris_manager_state.dart';
import 'package:shell/shared/mpris/model/mpris_playback_status.dart';
import 'package:shell/shared/mpris/model/mpris_player.dart';
import 'package:shell/shared/mpris/model/mpris_track.dart';
import 'package:shell/shared/mpris/provider/mpris_manager.dart';

class _FakeMprisManager extends MprisManager {
  _FakeMprisManager(this._state);

  final MprisManagerState _state;

  @override
  Future<MprisManagerState> build() async => _state;
}

/// A playing player, with art at [artUrl] when given; its track lasts
/// [length] (none: a live stream).
MprisPlayer testPlayer({
  String? artUrl,
  Duration? length = const Duration(minutes: 3),
}) => MprisPlayer(
  busName: 'org.mpris.MediaPlayer2.player',
  identity: 'Player',
  playbackStatus: MprisPlaybackStatus.playing,
  track: MprisTrack(
    title: 'A track title long enough to be cut short in the card',
    artists: const ['An artist'],
    artUrl: artUrl,
    length: length,
  ),
  position: const Duration(minutes: 1),
  canGoNext: true,
  canGoPrevious: true,
  canPlay: true,
  canPause: true,
  canSeek: true,
  canControl: true,
  canRaise: true,
);

/// Pumps the media card for [player] at [width], a Helm column's content.
Future<void> pumpMediaCard(
  WidgetTester tester, {
  required MprisPlayer player,
  double width = 380,
  ThemeData? theme,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        privateApplicationsProvider.overrideWithValue(const ISetConst({})),
        mprisManagerProvider.overrideWith(
          () => _FakeMprisManager(
            MprisManagerState(players: {player.busName: player}.lock),
          ),
        ),
      ],
      child: MaterialApp(
        theme: theme,
        localizationsDelegates: shellLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: Consumer(
                builder: (context, ref, _) =>
                    mediaPlayerSection(ref) ?? const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Rect _rect(WidgetTester tester, Finder finder) => tester.getRect(finder.first);

void main() {
  testWidgets('play/pause sits right of the track, previous and next around '
      'the progress bar', (tester) async {
    await pumpMediaCard(tester, player: testPlayer());
    final title = _rect(tester, find.textContaining('A track title'));
    final play = _rect(tester, find.byTooltip('Pause'));
    final shuffle = _rect(tester, find.byTooltip('Shuffle'));
    final previous = _rect(tester, find.byTooltip('Previous'));
    final bar = _rect(tester, find.byType(Slider));
    final next = _rect(tester, find.byTooltip('Next'));
    final repeat = _rect(tester, find.byTooltip('Repeat'));

    expect(play.left, greaterThanOrEqualTo(title.right));
    expect(play.height, greaterThan(previous.height));
    expect(previous.top, greaterThanOrEqualTo(play.bottom - 4));
    final row = [shuffle, previous, bar, next, repeat];
    for (var i = 1; i < row.length; i++) {
      expect(row[i].left, greaterThanOrEqualTo(row[i - 1].right));
      expect(row[i].center.dy, closeTo(previous.center.dy, 2));
    }
  });

  testWidgets('a track without a length keeps the card\'s height', (
    tester,
  ) async {
    await pumpMediaCard(tester, player: testPlayer());
    final height = tester.getSize(find.byType(Card)).height;
    // A new provider scope: an override does not change in place.
    await tester.pumpWidget(const SizedBox());
    await pumpMediaCard(tester, player: testPlayer(length: null));
    expect(find.byType(Slider).hitTestable(), findsNothing);
    expect(tester.getSize(find.byType(Card)).height, height);
  });

  testWidgets('between two tracks the card keeps the last one a moment', (
    tester,
  ) async {
    final player = testPlayer();
    await pumpMediaCard(tester, player: player);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Card)),
    );
    void play(MprisTrack track) =>
        container.read(mprisManagerProvider.notifier).state = AsyncData(
          MprisManagerState(
            players: {player.busName: player.copyWith(track: track)}.lock,
          ),
        );

    play(const MprisTrack());
    await tester.pump();
    expect(find.textContaining('A track title'), findsOneWidget);
    expect(find.text('Nothing playing'), findsNothing);

    play(const MprisTrack(title: 'The next track'));
    await tester.pump();
    expect(find.text('The next track'), findsOneWidget);

    // A player that stays silent: the card says so once the gap is over.
    play(const MprisTrack());
    await tester.pump();
    expect(find.text('The next track'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Nothing playing'), findsOneWidget);
  });

  testWidgets('dragging shows the times in place of previous and next', (
    tester,
  ) async {
    await pumpMediaCard(
      tester,
      player: testPlayer(length: const Duration(hours: 1, minutes: 2)),
    );
    final slider = tester.widget<Slider>(find.byType(Slider));
    final bar = _rect(tester, find.byType(Slider));
    final previous = _rect(tester, find.byTooltip('Previous'));
    final next = _rect(tester, find.byTooltip('Next'));
    expect(find.text('1:02:00'), findsNothing);

    final gesture = await tester.startGesture(bar.center);
    await tester.pump();
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    final length = _rect(tester, find.text('1:02:00'));
    final position = formatMediaTime(
      Duration(
        microseconds: tester.widget<Slider>(find.byType(Slider)).value.round(),
      ),
    );
    final selected = _rect(tester, find.text(position));
    expect(next.contains(length.center), isTrue);
    expect(previous.contains(selected.center), isTrue);
    expect(find.byTooltip('Previous').hitTestable(), findsNothing);
    expect(find.byTooltip('Next').hitTestable(), findsNothing);
    // The bar stays under the pointer, and follows it.
    expect(_rect(tester, find.byType(Slider)), bar);
    expect(
      tester.widget<Slider>(find.byType(Slider)).value,
      greaterThan(slider.value),
    );
    expect(tester.takeException(), isNull);

    await gesture.up();
    await tester.pump();
    expect(find.text('1:02:00'), findsNothing);
    expect(find.byTooltip('Previous').hitTestable(), findsOneWidget);
  });

  testWidgets('a track that ends under the drag brings the buttons back', (
    tester,
  ) async {
    final player = testPlayer();
    await pumpMediaCard(tester, player: player);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Card)),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(Slider)),
    );
    await tester.pump();
    expect(find.text('3:00'), findsOneWidget);
    container.read(mprisManagerProvider.notifier).state = AsyncData(
      MprisManagerState(
        players: {
          player.busName: player.copyWith(
            canSeek: false,
            track: const MprisTrack(title: 'A live stream'),
          ),
        }.lock,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byTooltip('Previous').hitTestable(), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a narrow column still fits the card', (tester) async {
    await pumpMediaCard(tester, player: testPlayer(), width: 340);
    expect(tester.takeException(), isNull);
  });
}
