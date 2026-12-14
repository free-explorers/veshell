import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/icon_background_image.dart';
import 'package:shell/application/provider/icon_file_from_query.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/resume_context.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/window_art.dart';
import 'package:shell/window/widget/window_placeholder.dart';

const _windowId = ApplicationTileId('placeholder-test');

class _FixedLocalizedEntry extends LocalizedDesktopEntryForId {
  _FixedLocalizedEntry(this._entry);

  final LocalizedDesktopEntry? _entry;

  @override
  Future<LocalizedDesktopEntry?> build(String appId) async => _entry;
}

LocalizedDesktopEntry _entry(String name) => LocalizedDesktopEntry(
  desktopEntry: const DesktopEntry(entries: {}),
  entries: {
    DesktopEntryKey.name.string: name,
    DesktopEntryKey.icon.string: 'brave',
  },
);

ui.Image _image() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 64, 64),
    ui.Paint()..color = const ui.Color(0xFF000000),
  );
  final picture = recorder.endRecording();
  final image = picture.toImageSync(64, 64);
  picture.dispose();
  return image;
}

Future<void> _pumpPlaceholder(
  WidgetTester tester,
  ApplicationTile window, {
  bool hasDesktopEntry = true,
  List<Override> overrides = const [],
  Size size = const Size(1280, 800),
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localizedDesktopEntryForIdProvider(
          window.properties.appId,
        ).overrideWith(
          () => _FixedLocalizedEntry(hasDesktopEntry ? _entry('Brave') : null),
        ),
        iconFileFromQueryProvider.overrideWith((ref, query) async => null),
        ...overrides,
      ],
      child: MaterialApp(
        localizationsDelegates: shellLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox.fromSize(
              size: size,
              child: WindowPlaceholder(window: window, isSelected: false),
            ),
          ),
        ),
      ),
    ),
  );
  // Resolve the desktop entry future and paint the resolved name.
  await tester.pump();
}

ApplicationTile _window({String? title, ResumeContext? resumeContext}) =>
    ApplicationTile(
      windowId: _windowId,
      properties: WindowProperties(appId: 'brave-browser', title: title),
      source: TileSource.client(resumeContext: resumeContext),
    );

void main() {
  for (final resumeContext in [
    null,
    ResumeContext(
      workingDirectory: Platform.environment['HOME'],
      capturedAt: DateTime(2026),
    ),
  ]) {
    testWidgets('every card says Click to start, never the saved title '
        '(${resumeContext == null ? 'new' : 'with a resume context'})', (
      tester,
    ) async {
      const savedTitle = 'Restore ~ — an arbitrarily long browser page title';

      await _pumpPlaceholder(
        tester,
        _window(title: savedTitle, resumeContext: resumeContext),
      );

      final label = tester.widget<Text>(find.text('Click to start'));
      expect(label.maxLines, 1);
      expect(label.overflow, TextOverflow.ellipsis);
      expect(find.textContaining(savedTitle), findsNothing);
      expect(find.textContaining('Resume'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('rebuilding the icon wash never clones a disposed image', (
    tester,
  ) async {
    final initialImage = _image();
    final replacementImage = _image();
    final pendingReplacement = Completer<ui.Image?>();
    var useReplacement = false;

    await _pumpPlaceholder(
      tester,
      _window(),
      overrides: [
        iconBackgroundImageProvider.overrideWith((ref, path) {
          if (useReplacement) {
            return pendingReplacement.future.then((image) {
              if (image != null) ref.onDispose(image.dispose);
              return image;
            });
          }
          ref.onDispose(initialImage.dispose);
          return initialImage;
        }),
      ],
    );
    await tester.pump();
    expect(find.byType(RawImage), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(WindowPlaceholder)),
    );
    useReplacement = true;
    container.invalidate(iconBackgroundImageProvider('brave'));
    // The provider disposed the old image before its replacement is ready.
    // Rebuilding with the old AsyncValue must not hand it to RawImage.
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(RawImage), findsNothing);

    pendingReplacement.complete(replacementImage);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(RawImage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without a desktop entry the saved title and command are shown', (
    tester,
  ) async {
    final window = _window(
      title: 'Saved document title',
      resumeContext: ResumeContext(
        argv: const ['/usr/bin/app', '--flag', 'document.txt'],
        capturedAt: DateTime(2026),
      ),
    );

    await _pumpPlaceholder(tester, window, hasDesktopEntry: false);

    expect(find.text('Saved document title'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ExecCommandEditor),
        matching: find.text('/usr/bin/app --flag document.txt'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'without a desktop entry the executable backs the saved command',
    (tester) async {
      final window = _window(
        resumeContext: ResumeContext(
          executable: '/usr/bin/app',
          capturedAt: DateTime(2026),
        ),
      );

      await _pumpPlaceholder(tester, window, hasDesktopEntry: false);

      expect(
        find.descendant(
          of: find.byType(ExecCommandEditor),
          matching: find.text('/usr/bin/app'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  group('artwork', () {
    final cover = File('/steam/librarycache/42/library_600x900.jpg');
    final header = File('/steam/librarycache/42/library_header.jpg');
    final artwork = windowArtProvider.overrideWith(
      (ref, args) => WindowArt(portrait: cover, landscape: header),
    );

    Iterable<File> shownFiles(WidgetTester tester) => tester
        .widgetList<Image>(find.byType(Image))
        .map((image) => image.image)
        .whereType<FileImage>()
        .map((image) => image.file);

    testWidgets('a wide placeholder shows the cover beside the title', (
      tester,
    ) async {
      await _pumpPlaceholder(
        tester,
        _window(),
        hasDesktopEntry: false,
        overrides: [artwork],
      );
      await tester.pump();

      expect(shownFiles(tester), [cover]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tall placeholder shows the header above the title', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(800, 1200)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpPlaceholder(
        tester,
        _window(),
        hasDesktopEntry: false,
        overrides: [artwork],
        size: const Size(800, 1200),
      );
      await tester.pump();

      expect(shownFiles(tester), [header]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('without artwork the icon stays', (tester) async {
      await _pumpPlaceholder(
        tester,
        _window(),
        overrides: [
          windowArtProvider.overrideWith((ref, args) => const WindowArt()),
        ],
      );
      await tester.pump();

      expect(shownFiles(tester), isEmpty);
      expect(tester.takeException(), isNull);
    });
  });
}
