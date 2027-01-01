import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shell/window/model/launch_burst_timing.serializable.dart';
import 'package:shell/window/provider/window_manager/launch_events.dart';
import 'package:shell/window/provider/window_manager/matching_utils.dart';

void main() {
  const empty = LaunchBurstTiming();

  LaunchBurstTiming withGaps(List<int> gaps, {bool alreadyRunning = false}) =>
      gaps.fold(
        empty,
        (timing, gap) => timing.withGap(
          'firefox',
          Duration(milliseconds: gap),
          alreadyRunning: alreadyRunning,
        ),
      );

  int waitMs(LaunchBurstTiming timing, {bool alreadyRunning = false}) => timing
      .settleWait('firefox', alreadyRunning: alreadyRunning)
      .inMilliseconds;

  test('an application without a history waits the minimum', () {
    expect(waitMs(empty), 200);
    expect(waitMs(empty, alreadyRunning: true), 200);
  });

  test('the wait covers the longest gap, with headroom', () {
    expect(waitMs(withGaps([300, 600, 250])), 900);
  });

  test('the wait stays within its bounds', () {
    expect(waitMs(withGaps([40])), 200);
    expect(waitMs(withGaps([2900])), 1500);
  });

  test('a slow launch is forgotten after ten others', () {
    expect(waitMs(withGaps([800, ...List.filled(9, 200)])), 1200);
    expect(waitMs(withGaps([800, ...List.filled(10, 200)])), 300);
  });

  test('launches of a running application leave the first ones alone', () {
    var timing = withGaps([800]);
    for (var i = 0; i < 20; i++) {
      timing = timing.withGap(
        'firefox',
        const Duration(milliseconds: 100),
        alreadyRunning: true,
      );
    }
    expect(waitMs(timing), 1200);
    expect(waitMs(timing, alreadyRunning: true), 200);
  });

  test('each application has its own wait', () {
    expect(
      withGaps([1000]).settleWait('code', alreadyRunning: false),
      minLaunchSettleWait,
    );
  });

  test('round-trips through JSON', () {
    final timing = withGaps([300, 600]);
    final json = jsonDecode(jsonEncode(timing)) as Map<String, dynamic>;
    expect(LaunchBurstTiming.fromJson(json), timing);
  });

  group('longestLaunchGap', () {
    final start = DateTime.utc(2027);
    const pageOne = 'Restored page one - Browser';
    const pageTwo = 'Another document two - Browser';

    LaunchEvent event(
      int ms,
      String id,
      String? title, {
      bool isArrival = false,
      bool isLate = false,
    }) => (
      at: start.add(Duration(milliseconds: ms)),
      metaWindowId: id,
      title: title,
      isArrival: isArrival,
      isLate: isLate,
    );

    int? gapMs(
      List<LaunchEvent> events, {
      Set<String> onTiles = const {'a', 'b'},
      List<String> stored = const [pageOne, pageTwo],
    }) => longestLaunchGap(events, stored, onTiles: onTiles)?.inMilliseconds;

    test('a single window teaches nothing', () {
      expect(gapMs([event(0, 'a', pageOne, isArrival: true)]), isNull);
    });

    test('the title that tells the windows apart counts, as they do', () {
      final windows = [
        event(0, 'a', 'Browser', isArrival: true),
        event(200, 'b', 'Browser', isArrival: true),
      ];
      expect(gapMs(windows), 200);
      expect(
        gapMs([
          ...windows,
          event(600, 'a', pageOne, isLate: true),
          event(700, 'b', pageTwo, isLate: true),
        ]),
        400,
      );
    });

    test('every gap up to the deciding title counts', () {
      expect(
        gapMs([
          event(0, 'a', 'Browser', isArrival: true),
          event(300, 'a', 'Loading'),
          event(500, 'a', pageOne),
          event(1400, 'a', 'Somewhere else'),
        ]),
        300,
      );
    });

    test('once a window is recognized, its next titles do not count', () {
      expect(
        gapMs([
          event(0, 'a', pageOne, isArrival: true),
          event(100, 'b', pageTwo, isArrival: true),
          event(900, 'a', '$pageOne!', isLate: true),
        ]),
        100,
      );
    });

    test('the application name does not recognize a window, even with a new '
        'tile that stores it', () {
      const name = 'Code - OSS';
      const workspace = 'opencode - veshell - Code - OSS';
      expect(
        gapMs(
          [
            event(0, 'a', name, isArrival: true),
            event(200, 'b', name, isArrival: true),
            event(900, 'a', workspace),
          ],
          stored: [name, workspace],
        ),
        700,
      );
    });

    test('a late window counts if it got a tile, whatever its title', () {
      final events = [
        event(0, 'a', pageOne, isArrival: true),
        event(900, 'b', 'Browser', isArrival: true, isLate: true),
      ];
      expect(gapMs(events), 900);
      expect(gapMs(events, onTiles: {'a'}), isNull);
    });

    test('a gap no wait covers is left out', () {
      expect(
        gapMs([
          event(0, 'a', 'Browser', isArrival: true),
          event(250, 'b', 'Browser', isArrival: true),
          event(2500, 'a', pageOne, isLate: true),
        ]),
        250,
      );
    });
  });

  group('titleIdentifiesWindow', () {
    test('a title that kept most of itself does', () {
      expect(
        titleIdentifiesWindow(
          'Inbox (3) - Mail - Mozilla Firefox',
          'Inbox (4) - Mail - Mozilla Firefox',
        ),
        isTrue,
      );
    });

    test('an application name on either side does not', () {
      const page = 'A rather long page title - Mozilla Firefox';
      expect(titleIdentifiesWindow('Mozilla Firefox', page), isFalse);
      expect(titleIdentifiesWindow(page, 'Mozilla Firefox'), isFalse);
      expect(titleIdentifiesWindow(null, page), isFalse);
    });
  });
}
