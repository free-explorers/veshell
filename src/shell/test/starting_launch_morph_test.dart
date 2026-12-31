import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/icon_file_from_query.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/starting_tiles.dart';
import 'package:shell/workspace/widget/tile_face.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launch_morph.dart';

class _NoLocalizedEntry extends LocalizedDesktopEntryForId {
  @override
  Future<LocalizedDesktopEntry?> build(String appId) async => null;
}

const _size = Size(800, 600);

const _windowId = ApplicationTileId('starting');

/// The morph of a launch that starts at once, over the tile [window] gives;
/// returns its request and whether it is done.
Future<(LaunchMorphRequest, bool Function())> _pump(
  WidgetTester tester,
  ValueNotifier<ApplicationTile> window,
) async {
  tester.view
    ..physicalSize = _size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final request = LaunchMorphRequest(
    item: LauncherApplication(
      LocalizedDesktopEntry(
        desktopEntry: const DesktopEntry(entries: {}, id: 'alpha'),
        entries: {DesktopEntryKey.name.string: 'Alpha'},
      ),
    ),
    origin: (
      item: const Rect.fromLTWH(100, 100, 80, 80),
      icon: const Rect.fromLTWH(110, 105, 60, 60),
      label: const Rect.fromLTWH(100, 166, 80, 14),
      section: null,
    ),
    launcherRect: Offset.zero & _size,
    fillsTile: true,
  );
  var done = false;
  final container = ProviderContainer(
    overrides: [
      localizedDesktopEntryForIdProvider.overrideWith2(
        (_) => _NoLocalizedEntry(),
      ),
      iconFileFromQueryProvider.overrideWith((ref, query) async => null),
    ],
  );
  addTearDown(container.dispose);
  container.read(startingTilesProvider.notifier).request(_windowId);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: window,
            builder: (context, window, _) => done
                ? const SizedBox.expand()
                : LaunchMorph(
                    window: window,
                    request: request,
                    onDone: () => done = true,
                  ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump();
  }
  return (request, () => done);
}

ValueNotifier<ApplicationTile> _window() => ValueNotifier(
  const ApplicationTile(
    windowId: _windowId,
    properties: WindowProperties(appId: 'alpha', title: 'Alpha'),
  ),
);

Finder get _tileInMorph => find.descendant(
  of: find.byType(LaunchMorph),
  matching: find.byType(TileFace),
);

void main() {
  testWidgets('the card grows into the whole tile, which shows in it, '
      'nothing flying', (tester) async {
    final window = _window();
    final (_, isDone) = await _pump(tester, window);

    await tester.pump(launchMorphDuration ~/ 2);
    expect(find.byKey(LaunchMorph.flyingTitleKey), findsNothing);
    expect(_tileInMorph, findsOneWidget);
    // Not the placeholder's card: the tile shows the launch full tile.
    await tester.pump(launchMorphDuration ~/ 2);
    expect(
      tester.getRect(find.byKey(LaunchMorph.flyingCardKey)),
      rectMoreOrLessEquals(Offset.zero & _size),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(isDone(), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a window that comes while the card grows shows in it at '
      'once, and the morph ends on time', (tester) async {
    final window = _window();
    final (_, isDone) = await _pump(tester, window);

    await tester.pump(launchMorphDuration ~/ 3);
    window.value = window.value.copyWith(metaWindowId: 'meta-alpha');
    await tester.pump();
    // The tile is drawn as it is, its window included: nothing else plays.
    expect(_tileInMorph, findsOneWidget);
    await tester.pump(launchMorphDuration);
    expect(isDone(), isTrue);
    expect(tester.takeException(), isNull);
  });
}
