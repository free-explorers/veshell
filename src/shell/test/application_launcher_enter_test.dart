import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_drawer_desktop_entries.dart';
import 'package:shell/browser_app/model/browser_bookmark.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/model/browser_visited_pages.serializable.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/files_places.dart';
import 'package:shell/file_explorer/provider/gtk_bookmarks.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/launcher/model/launcher_filter.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/shared/widget/labeled_switch.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/app_drawer/app_drawer.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/app_drawer/app_grid.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launch_options_bar.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launcher_bookmark_dialog.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launcher_results.dart';

import 'support/finders.dart';

/// The launcher's workspace, without persisted storage.
class _Workspace extends WorkspaceState {
  @override
  Workspace build(WorkspaceId workspaceId) => Workspace(
    workspaceId: workspaceId,
    applicationTiles: const IListConst([]),
    selectedIndex: 0,
    visibleLength: 1,
  );
}

/// The pages visited: two, the second one more often.
class _Visited extends BrowserVisitedPagesState {
  @override
  BrowserVisitedPages build() {
    final now = DateTime.now();
    return const BrowserVisitedPages()
        .withVisit(
          'https://beta.example.org/one',
          now: now,
          title: 'Notes on betas',
        )
        .withVisit('https://example.org/beta', now: now, title: 'Beta, twice')
        .withVisit('https://example.org/beta', now: now);
  }
}

/// The folders bookmarked, kept in memory.
class _Folders extends GtkBookmarks {
  @override
  Future<List<FilesPlace>> build() async => const [
    FilesPlace(path: '/srv/Data', name: 'Data', kind: FilesPlaceKind.bookmark),
  ];

  @override
  Future<void> set(String path, {String label = ''}) async =>
      state = AsyncData([
        for (final place in state.value!)
          if (place.path != path) place,
        FilesPlace(path: path, name: label, kind: FilesPlaceKind.bookmark),
      ]);

  @override
  Future<void> remove(String path) async => state = AsyncData([
    for (final place in state.value!)
      if (place.path != path) place,
  ]);
}

void main() {
  LocalizedDesktopEntry entry(String name) => LocalizedDesktopEntry(
    desktopEntry: DesktopEntry(entries: const {}, id: name),
    entries: {DesktopEntryKey.name.string: name},
  );

  late ProviderContainer container;

  /// Pumps the drawer over the real lists, [width] wide, with the search
  /// field focused; returns the launched items.
  Future<List<LauncherItem>> pumpDrawer(
    WidgetTester tester, {
    double width = 800,
    List<String> names = const ['Alpha', 'Beta', 'Gamma'],
    bool withBookmarks = false,
  }) async {
    final launched = <LauncherItem>[];
    container = ProviderContainer(
      overrides: [
        workspaceStateProvider('ws').overrideWith(_Workspace.new),
        appDrawerDesktopEntriesProvider.overrideWith(
          (ref) async => [for (final name in names) entry(name)],
        ),
        filesPlacesProvider.overrideWith((ref) async => const []),
        browserSearchEngineProvider.overrideWithValue(
          BrowserSearchEngine.duckduckgo,
        ),
        if (withBookmarks) ...[
          browserBookmarksProvider.overrideWithValue(const [
            BrowserBookmark(url: 'https://bookmark.org/', title: 'Bookmark'),
          ]),
          gtkBookmarksProvider.overrideWith(_Folders.new),
          gtkBookmarkedFoldersProvider.overrideWith(
            (ref) => ref.watch(gtkBookmarksProvider.future),
          ),
          browserVisitedPagesStateProvider.overrideWith(_Visited.new),
        ] else ...[
          browserBookmarksProvider.overrideWithValue(const []),
          gtkBookmarksProvider.overrideWithBuild((_, _) async => const []),
        ],
      ],
    );
    addTearDown(container.dispose);
    final searchFocusNode = FocusNode();
    addTearDown(searchFocusNode.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: AppDrawer(
                  workspaceId: 'ws',
                  onSelect: (item, _) async => launched.add(item),
                  searchFocusNode: searchFocusNode,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.showKeyboard(find.byType(TextField));
    await tester.pumpAndSettle();
    return launched;
  }

  List<String> names(Iterable<LauncherItem> items) => [
    for (final item in items) item.name,
  ];

  Future<void> pressEnter(WidgetTester tester) async {
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
  }

  /// What the grid lists, the most used row aside.
  List<String> gridNames(WidgetTester tester) => names(
    tester
        .widgetList<AppEntry>(
          find.descendant(
            of: find.byType(AppGridSliver),
            matching: find.byType(AppEntry),
          ),
        )
        .map((entry) => entry.item),
  );

  String? selectedName(WidgetTester tester) => tester
      .widgetList<AppEntry>(find.byType(AppEntry))
      .where((e) => e.isSelected)
      .map((e) => e.item.name)
      .singleOrNull;

  List<LauncherResult> results(WidgetTester tester) =>
      tester.widgetList<LauncherResult>(find.byType(LauncherResult)).toList();

  String? selectedResult(WidgetTester tester) => results(
    tester,
  ).where((result) => result.isSelected).singleOrNull?.item.name;

  String searchText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  bool fieldHasFocus(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus;

  group('the grid', () {
    testWidgets('Enter launches the first application', (tester) async {
      final launched = await pumpDrawer(tester);

      // Nothing launches until asked, and nothing is drawn as selected before
      // the keyboard is used.
      expect(launched, isEmpty);
      expect(selectedName(tester), isNull);

      await pressEnter(tester);

      expect(names(launched), ['Alpha']);
    });

    testWidgets('what was launched gets a card of its own', (tester) async {
      await pumpDrawer(tester);
      expect(find.byType(AppRow), findsNothing);

      await tester.tap(find.text('Gamma'));
      await tester.pumpAndSettle();

      final row = find.byType(AppRow);
      expect(row, findsOneWidget);
      expect(
        names(
          tester
              .widgetList<AppEntry>(
                find.descendant(of: row, matching: find.byType(AppEntry)),
              )
              .map((e) => e.item),
        ),
        ['Gamma'],
      );

      // The card leads the selection, and Down crosses into the grid below.
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(selectedName(tester), 'Alpha');
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(selectedName(tester), 'Gamma');

      // A search leaves both as they are.
      await search(tester, 'a');
      expect(row, findsOneWidget);
      expect(gridNames(tester), ['Alpha', 'Beta', 'Gamma']);
    });

    testWidgets('Right and Left move the selection by one item', (
      tester,
    ) async {
      final launched = await pumpDrawer(tester);

      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(selectedName(tester), 'Beta');
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(selectedName(tester), 'Gamma');
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(selectedName(tester), 'Beta');

      await pressEnter(tester);
      expect(names(launched), ['Beta']);
    });

    testWidgets('the selection ends on the cell adding a bookmark', (
      tester,
    ) async {
      final launched = await pumpDrawer(tester);
      for (var i = 0; i < 5; i++) {
        await press(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(selectedName(tester), isNull);
      await pressEnter(tester);
      expect(launched, isEmpty);
      expect(find.byType(LauncherBookmarkDialog), findsOneWidget);
    });

    testWidgets('Down and Up move the selection by a row', (tester) async {
      // Narrow enough for two columns: Alpha Beta / Gamma Add.
      final launched = await pumpDrawer(tester, width: 300);

      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(selectedName(tester), 'Gamma');
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(selectedName(tester), 'Alpha');

      await press(tester, LogicalKeyboardKey.arrowDown);
      await pressEnter(tester);
      expect(names(launched), ['Gamma']);
    });

    testWidgets('mixes applications, sites and folders in one order', (
      tester,
    ) async {
      final launched = await pumpDrawer(tester, withBookmarks: true);
      expect(gridNames(tester), ['Alpha', 'Beta', 'Bookmark', 'Data', 'Gamma']);

      await tester.tap(find.text('Data'));
      await tester.pumpAndSettle();
      expect(
        launched.single.nativeState,
        const FilesNativeState(path: '/srv/Data'),
      );
      // It is used now, as an application would be.
      expect(
        find.descendant(of: find.byType(AppRow), matching: find.text('Data')),
        findsOneWidget,
      );
    });

    testWidgets('the filter leaves the search alone, and is kept', (
      tester,
    ) async {
      await pumpDrawer(tester, withBookmarks: true);

      await tester.tap(find.text('Folders'));
      await tester.pumpAndSettle();
      expect(gridNames(tester), ['Data']);
      expect(find.text('Add'), findsOneWidget);
      expect(fieldHasFocus(tester), isTrue);
      expect(
        container.read(workspaceStateProvider('ws')).launcherFilter,
        LauncherFilter.folders,
      );

      await tester.tap(find.text('Applications'));
      await tester.pumpAndSettle();
      expect(gridNames(tester), ['Alpha', 'Beta', 'Gamma']);
      expect(find.text('Add'), findsNothing);

      await search(tester, 'dat');
      expect(selectedResult(tester), 'Data');
    });

    testWidgets("a bookmark's menu renames and removes it", (tester) async {
      await pumpDrawer(tester, withBookmarks: true);

      Future<void> openMenu(String name) async {
        await tester.tap(find.text(name), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
      }

      // An application has none.
      await openMenu('Alpha');
      expect(find.byType(MenuItemButton), findsNothing);

      // The menu has the keyboard, and gives it back.
      await openMenu('Data');
      expect(find.byType(MenuItemButton), findsNWidgets(2));
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.byType(MenuItemButton), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );

      await openMenu('Data');
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(LauncherBookmarkDialog),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(field).controller!.text, 'Data');
      await tester.enterText(field, 'Server');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(LauncherBookmarkDialog), findsNothing);
      expect(gridNames(tester), contains('Server'));
      expect(fieldHasFocus(tester), isTrue);

      await openMenu('Server');
      await tester.tap(find.text('Remove bookmark'));
      await tester.pumpAndSettle();
      expect(gridNames(tester), isNot(contains('Server')));
    });

    testWidgets('a folder that does not exist is not added', (tester) async {
      await pumpDrawer(tester, withBookmarks: true);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      final target = find
          .descendant(
            of: find.byType(LauncherBookmarkDialog),
            matching: find.byType(TextField),
          )
          .first;

      await tester.enterText(target, '/no/such/folder');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.text('This folder does not exist'), findsOneWidget);

      await tester.enterText(target, 'two words');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.text('Neither an address nor a folder'), findsOneWidget);

      await tester.enterText(target, '/');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.byType(LauncherBookmarkDialog), findsNothing);
      expect(
        container.read(gtkBookmarksProvider).value!.map((place) => place.path),
        ['/srv/Data', '/'],
      );
    });
  });

  group('the search', () {
    testWidgets('typing offers what matches, over the same grid', (
      tester,
    ) async {
      final launched = await pumpDrawer(tester);

      await search(tester, 'GAM');
      expect(names(results(tester).map((result) => result.item)), [
        'Gamma',
        'GAM',
      ]);
      expect(selectedResult(tester), 'Gamma');
      expect(gridNames(tester), ['Alpha', 'Beta', 'Gamma']);
      expect(selectedName(tester), isNull);

      await pressEnter(tester);

      expect(names(launched), ['Gamma']);
      // Launching clears it.
      expect(searchText(tester), isEmpty);
      expect(find.byType(LauncherResults), findsNothing);
    });

    testWidgets('what starts with it comes first, then the most used', (
      tester,
    ) async {
      final launched = await pumpDrawer(tester, withBookmarks: true);
      await search(tester, 'beta');
      expect(names(results(tester).map((result) => result.item)), [
        // Both by their name; the page is the one used.
        'Beta, twice',
        // By its address.
        'Notes on betas',
        'Beta',
        'beta',
      ]);

      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(selectedResult(tester), 'Beta');
      await press(tester, LogicalKeyboardKey.arrowUp);
      await pressEnter(tester);
      expect(
        (launched.single.nativeState! as BrowserNativeState).url,
        'https://beta.example.org/one',
      );
    });

    testWidgets('a visited page can be forgotten', (tester) async {
      await pumpDrawer(tester, withBookmarks: true);
      await search(tester, 'twice');
      expect(selectedResult(tester), 'Beta, twice');
      await tester.tap(find.byTooltip('Remove from history'));
      await tester.pumpAndSettle();
      expect(names(results(tester).map((result) => result.item)), ['twice']);
      expect(fieldHasFocus(tester), isTrue);
    });

    testWidgets('matching nothing, it leads to Web', (tester) async {
      final launched = await pumpDrawer(tester);
      await search(tester, 'zzz');
      expect(find.text('Search “zzz” in Web'), findsOneWidget);
      await pressEnter(tester);
      expect(
        (launched.single.nativeState! as BrowserNativeState).url,
        'https://duckduckgo.com/?q=zzz',
      );
    });

    testWidgets('Ctrl+Enter always searches in Web', (tester) async {
      final launched = await pumpDrawer(tester);
      await search(tester, 'alpha');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(launched.single, isA<LauncherWebSearch>());
    });

    testWidgets('an address is opened first', (tester) async {
      final launched = await pumpDrawer(tester);
      await search(tester, 'alpha.org');
      expect(find.text('Open alpha.org'), findsOneWidget);
      await pressEnter(tester);
      expect(
        (launched.single.nativeState! as BrowserNativeState).url,
        'https://alpha.org',
      );
    });

    testWidgets('Escape and a click outside close it and keep the text', (
      tester,
    ) async {
      final launched = await pumpDrawer(tester);
      await search(tester, 'be');
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.byType(LauncherResults), findsNothing);
      expect(searchText(tester), 'be');

      // Down asks for them again.
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(selectedResult(tester), 'Beta');

      await tester.tapAt(const Offset(4, 590));
      await tester.pumpAndSettle();
      expect(find.byType(LauncherResults), findsNothing);
      expect(searchText(tester), 'be');
      expect(fieldHasFocus(tester), isTrue);

      // So does a click in the field.
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(selectedResult(tester), 'Beta');
      expect(launched, isEmpty);
    });

    testWidgets('an empty field shows nothing', (tester) async {
      await pumpDrawer(tester);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(find.byType(LauncherResults), findsNothing);
      expect(find.byTooltip('Clear search'), findsNothing);

      await search(tester, 'be');
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      expect(searchText(tester), isEmpty);
      expect(find.byType(LauncherResults), findsNothing);
    });

    testWidgets('the options do not close it', (tester) async {
      // Wide enough for them to be beside the field, not under the results.
      await tester.binding.setSurfaceSize(const Size(1200, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpDrawer(tester, width: 1200);
      await search(tester, 'be');
      for (final (name, icon, effect) in [
        ('Persistent', MdiIcons.pin, 'The tile stays when it is closed'),
        (
          'Private',
          MdiIcons.incognito,
          'What it shows may be saved and captured',
        ),
      ]) {
        // Its tooltip names it, as nothing else does.
        expect(find.text(name), findsNothing);
        expect(find.byTooltip('$name – $effect'), findsOneWidget);
        final option = find.byKey(ValueKey('launch$name'));
        final button = find.descendant(
          of: option,
          matching: find.byType(Switch),
        );
        // As much room at its end as above and below it.
        final fill = tester.getRect(
          find
              .ancestor(
                of: find.ancestor(
                  of: button,
                  matching: find.byType(LabeledSwitch),
                ),
                matching: find.byType(Material),
              )
              .first,
        );
        final track = tester.getRect(button).deflate(4);
        expect(fill.right - track.right, (fill.height - 32) / 2);
        final before = tester.widget<Switch>(button).value;
        await tester.tap(find.descendant(of: option, matching: findIcon(icon)));
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(button).value, !before);
        expect(selectedResult(tester), 'Beta');
      }
    });

    testWidgets('the engine is chosen from its menu', (tester) async {
      await pumpDrawer(tester);
      await search(tester, 'be');
      await tester.tap(find.byTooltip('Search engine'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(MenuItemButton, 'Qwant'), findsOneWidget);
      // Its menu is not a click outside the results.
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.byType(LauncherResults), findsOneWidget);
      expect(fieldHasFocus(tester), isTrue);
    });
  });

  group('the whole tile scrolls', () {
    final many = [
      for (var i = 0; i < 60; i++) 'App ${i.toString().padLeft(2, '0')}',
    ];

    ScrollPosition tileScroll(WidgetTester tester) => tester
        .state<ScrollableState>(
          find
              .byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              )
              .first,
        )
        .position;

    testWidgets('browsing scrolls the search away, typing brings it back', (
      tester,
    ) async {
      await pumpDrawer(tester, names: many);

      await tester.drag(find.byType(AppEntry).first, const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(tileScroll(tester).pixels, greaterThan(0));

      // The field kept the keyboard while out of view.
      final field = find.byType(TextField, skipOffstage: false);
      expect(field.hitTestable(), findsNothing);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      await tester.enterText(field, 'app 1');
      await tester.pumpAndSettle();
      expect(tileScroll(tester).pixels, 0);
      // Seven, and the search in Web, right below the field.
      expect(results(tester), hasLength(8));
      expect(
        tester.getTopLeft(find.byType(LauncherResults)).dy,
        tester.getBottomLeft(find.byType(TextField)).dy + 8,
      );
    });

    testWidgets('the selection scrolls into view', (tester) async {
      await pumpDrawer(tester, names: many);

      for (var i = 0; i < 8; i++) {
        await press(tester, LogicalKeyboardKey.arrowDown);
      }
      final selected = find.byWidgetPredicate(
        (w) => w is AppEntry && w.isSelected,
      );
      expect(tileScroll(tester).pixels, greaterThan(0));
      expect(
        tester.getRect(selected).bottom,
        lessThanOrEqualTo(tester.getSize(find.byType(AppDrawer)).height),
      );
    });

    testWidgets('the options end where the grid does in a wide launcher', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(2000, 900);
      addTearDown(tester.view.reset);
      await pumpDrawer(tester, width: 2000);

      final field = tester.getRect(find.byType(TextField));
      final options = tester.getRect(find.byType(LaunchOptionsBar));
      // As far from the right as the field is from the left.
      expect(options.right, moreOrLessEquals(2000 - field.left));
      expect(options.left, greaterThan(field.right + 100));
    });

    testWidgets('a short list still fills the card to the bottom', (
      tester,
    ) async {
      await pumpDrawer(tester);

      final card = tester.renderObject<RenderSliver>(
        find.byType(DecoratedSliver),
      );
      final drawerHeight = tester.getSize(find.byType(AppDrawer)).height;
      // Shortest side 600 → 36 px margins; the card ends one margin above
      // the bottom.
      expect(
        card.constraints.precedingScrollExtent + card.geometry!.scrollExtent,
        closeTo(drawerHeight - 36, 0.5),
      );
    });
  });
}
