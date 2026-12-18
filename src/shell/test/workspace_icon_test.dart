import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart' hide Notification;
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/capture/provider/recording_workspaces.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/model/notification.serializable.dart';
import 'package:shell/notification/provider/notification_routing.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/screen/provider/workspace_display_mode.dart';
import 'package:shell/screen/widget/workspace_icon.dart';
import 'package:shell/screen/widget/workspace_list.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

import 'support/finders.dart';

const _screen = 'screen-1';
const _workspace = 'ws-1';

/// Windows `w0`, `w1`... of the applications named by this map.
final _appIdOfWindow = {
  'w0': 'editor',
  'w1': 'browser',
  'w2': 'editor',
  'w3': 'player',
  'w4': 'chat',
  'w5': 'mail',
  for (final id in _pageOfWindow.keys) id: 'veshell.browser',
};

/// The pages of the Web tiles among them, by their window.
const _pageOfWindow = {
  'page': BrowserNativeState(url: 'https://a.org'),
  'private1': BrowserNativeState(url: 'https://b.org', private: true),
  'private2': BrowserNativeState(url: 'https://c.org', private: true),
};

class _FixedScreenState extends ScreenState {
  @override
  Screen build(ScreenId screenId) => Screen(
    screenId: screenId,
    workspaceList: const IListConst<String>([_workspace]),
    selectedIndex: 0,
  );
}

class _FixedWindowState extends ApplicationTileState {
  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: WindowProperties(appId: _appIdOfWindow[windowId.uuid]!),
    source: switch (_pageOfWindow[windowId.uuid]) {
      final page? => TileSource.native(state: page),
      null => const TileSource.client(),
    },
  );

  void show(BrowserNativeState page) =>
      state = state.copyWith(source: TileSource.native(state: page));
}

class _NoLocalizedEntry extends LocalizedDesktopEntryForId {
  @override
  Future<LocalizedDesktopEntry?> build(String appId) async => null;
}

class _FakeWorkspaceState extends WorkspaceState {
  _FakeWorkspaceState(this._initial);
  final Workspace _initial;

  @override
  Workspace build(WorkspaceId workspaceId) => _initial;

  @override
  Future<void> setForcedCategory(WorkspaceCategory? category) async {
    state = state.copyWith(forcedCategory: category);
  }
}

Workspace _workspaceOf(
  int windowCount, {
  WorkspaceCategory? category = WorkspaceCategory.Development,
  WorkspaceCategory? forcedCategory,
}) => Workspace(
  workspaceId: _workspace,
  applicationTiles: [
    for (var i = 0; i < windowCount; i++) ApplicationTileId('w$i'),
  ].lock,
  selectedIndex: 0,
  visibleLength: 1,
  category: category,
  forcedCategory: forcedCategory,
);

Future<_FakeWorkspaceState> _pumpButton(
  WidgetTester tester,
  Workspace workspace,
  WorkspaceDisplayMode mode,
) async {
  final state = _FakeWorkspaceState(workspace);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        screenStateProvider(_screen).overrideWith(_FixedScreenState.new),
        workspaceStateProvider(_workspace).overrideWith(() => state),
        applicationTileStateProvider.overrideWith2((_) => _FixedWindowState()),
        localizedDesktopEntryForIdProvider.overrideWith2(
          (_) => _NoLocalizedEntry(),
        ),
        currentWorkspaceDisplayModeProvider.overrideWithValue(mode),
        unreadNotificationsForWorkspaceProvider(
          _workspace,
        ).overrideWithValue(const IListConst<Notification>([])),
        recordingWorkspacesProvider.overrideWithValue(
          const ISetConst<WorkspaceId>({}),
        ),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 48,
              height: 48,
              child: WorkspaceListButton(
                workspaceId: _workspace,
                screenId: _screen,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return state;
}

Finder get _appIcons => find.byType(AppIconById);

WorkspaceCategory? _shownCategory(WidgetTester tester) {
  final icons = find.byType(CategoryIcon);
  if (icons.evaluate().isEmpty) return null;
  return tester.widget<CategoryIcon>(icons).category;
}

void main() {
  testWidgets('a Web tile counts by what its icon shows', (tester) async {
    await _pumpButton(
      tester,
      _workspaceOf(0).copyWith(
        applicationTiles: [
          for (final id in _pageOfWindow.keys) ApplicationTileId(id),
        ].lock,
      ),
      WorkspaceDisplayMode.hybrid,
    );

    // One application: its icons, not the category. The two private pages
    // count as one, and come first.
    expect(_shownCategory(tester), isNull);
    final icons = tester.widget<SplitIcon>(find.byType(SplitIcon)).children;
    expect(icons, hasLength(2));
    expect(icons.last, isA<AppIconById>());

    // A page turned private joins them.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SplitIcon)),
    );
    (container.read(
              applicationTileStateProvider(
                const ApplicationTileId('page'),
              ).notifier,
            )
            as _FixedWindowState)
        .show(const BrowserNativeState(private: true));
    await tester.pump();
    expect(
      tester.widget<SplitIcon>(find.byType(SplitIcon)).children,
      hasLength(1),
    );
  });

  test('applications rank by presence, ties in order of appearance', () {
    expect(rankApplications(['a', 'b', 'c', 'b', 'd', 'c', 'b']), [
      'b',
      'c',
      'a',
      'd',
    ]);
  });

  group('split icon shares', () {
    const size = Size.square(24);
    bool inShare(int index, int count, Offset point) => SplitIconShareClipper(
      index: index,
      count: count,
    ).getClip(size).contains(point);
    List<int> sharesAt(int count, Offset point) => [
      for (var i = 0; i < count; i++)
        if (inShare(i, count, point)) i,
    ];

    test('two: left and right halves, split by a gap', () {
      expect(sharesAt(2, const Offset(4, 12)), [0]);
      expect(sharesAt(2, const Offset(20, 12)), [1]);
      expect(sharesAt(2, const Offset(12, 12)), isEmpty);
    });

    test('three: wedges of a disc, the first on top', () {
      expect(sharesAt(3, const Offset(12, 3)), [0]);
      expect(sharesAt(3, const Offset(19, 17)), [1]);
      expect(sharesAt(3, const Offset(5, 17)), [2]);
      // Between the wedges, and outside the disc.
      expect(sharesAt(3, const Offset(12, 20)), isEmpty);
      expect(sharesAt(3, const Offset(1, 1)), isEmpty);
    });

    test('four: quarters in reading order, split by gaps', () {
      expect(sharesAt(4, const Offset(4, 4)), [0]);
      expect(sharesAt(4, const Offset(20, 4)), [1]);
      expect(sharesAt(4, const Offset(4, 20)), [2]);
      expect(sharesAt(4, const Offset(20, 20)), [3]);
      expect(sharesAt(4, const Offset(12, 4)), isEmpty);
      expect(sharesAt(4, const Offset(4, 12)), isEmpty);
    });
  });

  group('workspace icon', () {
    testWidgets('hybrid: a single application shows its icon', (tester) async {
      // w0 and w2 are both the editor.
      final workspace = _workspaceOf(1).copyWith(
        applicationTiles: const [
          ApplicationTileId('w0'),
          ApplicationTileId('w2'),
        ].lock,
      );
      await _pumpButton(tester, workspace, WorkspaceDisplayMode.hybrid);
      expect(_appIcons, findsOneWidget);
      expect(_shownCategory(tester), isNull);
    });

    testWidgets('hybrid: several applications show the category', (
      tester,
    ) async {
      await _pumpButton(tester, _workspaceOf(2), WorkspaceDisplayMode.hybrid);
      expect(_appIcons, findsNothing);
      expect(_shownCategory(tester), WorkspaceCategory.Development);
    });

    testWidgets('hybrid: several uncategorized applications share the icon', (
      tester,
    ) async {
      await _pumpButton(
        tester,
        _workspaceOf(2, category: null),
        WorkspaceDisplayMode.hybrid,
      );
      expect(_appIcons, findsNWidgets(2));
    });

    testWidgets('category: always the category, System when unknown', (
      tester,
    ) async {
      await _pumpButton(
        tester,
        _workspaceOf(1, category: null),
        WorkspaceDisplayMode.category,
      );
      expect(_shownCategory(tester), WorkspaceCategory.System);
    });

    for (final (windows, shares) in [(1, 1), (2, 2), (4, 3), (5, 4), (6, 4)]) {
      testWidgets('application: $windows windows share $shares ways', (
        tester,
      ) async {
        await _pumpButton(
          tester,
          _workspaceOf(windows),
          WorkspaceDisplayMode.application,
        );
        expect(_appIcons, findsNWidgets(shares));
        expect(_shownCategory(tester), isNull);
        // The editor has two windows from four on: it takes the first share.
        if (windows >= 4) {
          expect(tester.widgetList<AppIconById>(_appIcons).first.id, 'editor');
        }
      });
    }

    testWidgets('a fixed category wins over the mode', (tester) async {
      await _pumpButton(
        tester,
        _workspaceOf(3, forcedCategory: WorkspaceCategory.Game),
        WorkspaceDisplayMode.application,
      );
      expect(_appIcons, findsNothing);
      expect(_shownCategory(tester), WorkspaceCategory.Game);
    });

    testWidgets('the button menu fixes the category, then releases it', (
      tester,
    ) async {
      final state = await _pumpButton(
        tester,
        _workspaceOf(2),
        WorkspaceDisplayMode.application,
      );
      Future<void> pick(String label) async {
        await tester.tap(
          find.byType(WorkspaceListButton),
          buttons: kSecondaryButton,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Workspace icon'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await pick('Game');
      expect(state.state.forcedCategory, WorkspaceCategory.Game);
      expect(_shownCategory(tester), WorkspaceCategory.Game);

      await pick('Automatic');
      expect(state.state.forcedCategory, isNull);
      expect(_appIcons, findsNWidgets(2));
    });

    testWidgets('an empty workspace is the "+", opening no menu', (
      tester,
    ) async {
      // Fixed before its windows left: the "+" shows all the same.
      await _pumpButton(
        tester,
        _workspaceOf(0, forcedCategory: WorkspaceCategory.Game),
        WorkspaceDisplayMode.application,
      );
      await tester.tap(
        find.byType(WorkspaceListButton),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('Workspace icon'), findsNothing);
      expect(findIcon(MdiIcons.plus), findsOneWidget);
    });
  });
}
