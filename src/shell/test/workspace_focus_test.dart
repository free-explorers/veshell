import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_drawer_desktop_entries.dart';
import 'package:shell/application/provider/icon_file_from_query.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/file_explorer/provider/gtk_bookmarks.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/monitor/provider/active_monitor_ids.dart';
import 'package:shell/monitor/provider/monitor_by_view_id.dart';
import 'package:shell/monitor/provider/platform_focused_view.dart';
import 'package:shell/monitor/widget/current_screen_id.dart' as monitor;
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/model/screen_manager_state.serializable.dart';
import 'package:shell/screen/provider/screen_for_view.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/screen/widget/focus_follows_mouse.dart';
import 'package:shell/settings/provider/state/focus_follows_mouse_setting.dart';
import 'package:shell/settings/provider/state/focus_indicator_setting.dart';
import 'package:shell/shortcut_manager/model/navigation_intents.dart';
import 'package:shell/status_bar/provider/status_bar_settings.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_manager_state.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/application_launcher.dart';
import 'package:shell/workspace/widget/workspace.dart';

const _screen = 'screen-1';
const _workspace = 'ws-1';

const _mode = Mode(size: Size(1920, 1080), refreshRate: 60000);

/// A minimal connected-monitor projection for the providers under test.
Monitor _monitor(String name, {required int viewId}) => Monitor(
  name: name,
  description: '$name panel',
  physicalProperties: const PhysicalProperties(
    size: Size(600, 340),
    make: 'Acme',
    model: 'Panel',
  ),
  scale: 1,
  location: Offset.zero,
  currentMode: _mode,
  preferredMode: _mode,
  modes: const [_mode],
  viewId: viewId,
);

class _FakeWindowManager extends WindowManager {
  @override
  WindowManagerState build() => WindowManagerState(windows: <WindowId>{}.lock);
}

/// A screen showing [_workspace], without persisted storage: the workspaces
/// read their screen (its zen mode).
class _FixedScreenState extends ScreenState {
  @override
  Screen build(ScreenId screenId) => Screen(
    screenId: screenId,
    workspaceList: const IListConst([_workspace]),
    selectedIndex: 0,
  );
}

class _FakeWorkspaceState extends WorkspaceState {
  @override
  Workspace build(WorkspaceId workspaceId) => Workspace(
    workspaceId: workspaceId,
    applicationTiles: <ApplicationTileId>[].lock,
    selectedIndex: 0,
    visibleLength: 1,
  );
}

class _FakeWindowState extends ApplicationTileState {
  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: 'Alpha', title: 'Alpha'),
  );
}

class _NoLocalizedEntry extends LocalizedDesktopEntryForId {
  @override
  Future<LocalizedDesktopEntry?> build(String appId) async => null;
}

/// A window's tile and the launcher, side by side.
class _TwoTilesWorkspaceState extends WorkspaceState {
  _TwoTilesWorkspaceState(this.windowId);

  final ApplicationTileId windowId;

  @override
  Workspace build(WorkspaceId workspaceId) => Workspace(
    workspaceId: workspaceId,
    applicationTiles: [windowId].lock,
    selectedIndex: 0,
    visibleLength: 2,
  );
}

/// Whether the primary focus currently lives inside [WorkspaceWidget], which is
/// what keeps the screen-level hotkeys working.
bool _focusIsInWorkspace() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.findAncestorWidgetOfExactType<WorkspaceWidget>() != null;
}

/// Whether focus reached a child (the launcher search field) rather than being
/// parked on the workspace scope itself.
bool _focusIsInSearchField() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.findAncestorWidgetOfExactType<TextField>() != null;
}

/// The workspace that currently owns the primary focus, or `null`.
String? _focusedWorkspaceId() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return null;
  return context.findAncestorWidgetOfExactType<WorkspaceWidget>()?.workspaceId;
}

void main() {
  testWidgets('a workspace regains focus when reselected', (tester) async {
    final selected = ValueNotifier(true);
    addTearDown(selected.dispose);

    final container = ProviderContainer(
      overrides: [
        screenManagerProvider.overrideWithValue(
          ScreenManagerState(screenIds: {_screen}.lock),
        ),
        // The compositor focuses the monitor that renders `_screen`.
        monitorByViewIdProvider(1).overrideWithValue('M'),
        screenForViewProvider(1).overrideWithValue(_screen),
        windowManagerProvider.overrideWith(_FakeWindowManager.new),
        focusIndicatorSettingProvider.overrideWithValue(FocusIndicator.border),
        statusBarSettingsProvider.overrideWithValue(statusBarSettingsFallback),
        screenStateProvider.overrideWith(_FixedScreenState.new),
        workspaceStateProvider(
          _workspace,
        ).overrideWith(_FakeWorkspaceState.new),
        appDrawerDesktopEntriesProvider.overrideWithValue(
          const AsyncData(<LocalizedDesktopEntry>[]),
        ),
        browserBookmarksProvider.overrideWithValue(const []),
        browserSearchEngineProvider.overrideWithValue(
          BrowserSearchEngine.duckduckgo,
        ),
        gtkBookmarksProvider.overrideWithBuild((_, _) async => const []),
        activeMonitorIdsProvider.overrideWithValue(const ISetConst({})),
      ],
    );
    addTearDown(container.dispose);
    container.read(platformFocusedViewIdProvider.notifier).set(1);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: CurrentScreenId(
            screenId: _screen,
            child: Scaffold(
              body: FocusScope(
                child: ValueListenableBuilder<bool>(
                  valueListenable: selected,
                  builder: (context, isSelected, _) => Center(
                    child: SizedBox(
                      width: 400,
                      height: 400,
                      child: WorkspaceWidget(
                        workspaceId: _workspace,
                        isSelected: isSelected,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The launcher's search field autofocuses on mount.
    expect(_focusIsInWorkspace(), isTrue);

    // Deselecting the workspace drops its focus.
    selected.value = false;
    await tester.pumpAndSettle();
    expect(_focusIsInWorkspace(), isFalse);

    // Reselecting it must move focus back into the workspace even though the
    // page was never deactivated, so `FocusScope.autofocus` alone would no-op.
    selected.value = true;
    await tester.pumpAndSettle();
    expect(_focusIsInWorkspace(), isTrue);

    // The workspace scope must not make its descendants unfocusable: the
    // launcher search field is still reachable and can take focus.
    await tester.tap(
      find.descendant(
        of: find.byType(ApplicationLauncherTileable),
        matching: find.byType(TextField),
      ),
    );
    await tester.pumpAndSettle();
    expect(_focusIsInSearchField(), isTrue);
  });

  testWidgets('a workspace forwards navigation it does not own upwards', (
    tester,
  ) async {
    final forwarded = <NavigationDirection>[];

    final container = ProviderContainer(
      overrides: [
        screenManagerProvider.overrideWithValue(
          ScreenManagerState(screenIds: {_screen}.lock),
        ),
        monitorByViewIdProvider(1).overrideWithValue('M'),
        screenForViewProvider(1).overrideWithValue(_screen),
        windowManagerProvider.overrideWith(_FakeWindowManager.new),
        focusIndicatorSettingProvider.overrideWithValue(FocusIndicator.border),
        statusBarSettingsProvider.overrideWithValue(statusBarSettingsFallback),
        screenStateProvider.overrideWith(_FixedScreenState.new),
        workspaceStateProvider(
          _workspace,
        ).overrideWith(_FakeWorkspaceState.new),
        appDrawerDesktopEntriesProvider.overrideWithValue(
          const AsyncData(<LocalizedDesktopEntry>[]),
        ),
        browserBookmarksProvider.overrideWithValue(const []),
        browserSearchEngineProvider.overrideWithValue(
          BrowserSearchEngine.duckduckgo,
        ),
        gtkBookmarksProvider.overrideWithBuild((_, _) async => const []),
        activeMonitorIdsProvider.overrideWithValue(const ISetConst({})),
      ],
    );
    addTearDown(container.dispose);
    container.read(platformFocusedViewIdProvider.notifier).set(1);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: CurrentScreenId(
            screenId: _screen,
            child: Scaffold(
              body: Actions(
                // Stands in for the enclosing screen, which owns the vertical
                // axis.
                actions: {
                  NavigateIntent: CallbackAction<NavigateIntent>(
                    onInvoke: (intent) {
                      forwarded.add(intent.direction);
                      return null;
                    },
                  ),
                },
                child: const WorkspaceWidget(
                  workspaceId: _workspace,
                  isSelected: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = FocusManager.instance.primaryFocus!.context!;
    Actions.invoke(context, const NavigateIntent(NavigationDirection.up));
    Actions.invoke(context, const NavigateIntent(NavigationDirection.down));
    expect(forwarded, [NavigationDirection.up, NavigationDirection.down]);

    // Horizontal navigation belongs to the workspace and must not be forwarded.
    Actions.invoke(context, const NavigateIntent(NavigationDirection.left));
    Actions.invoke(context, const NavigateIntent(NavigationDirection.right));
    expect(forwarded, [NavigationDirection.up, NavigationDirection.down]);
  });

  testWidgets('only the compositor-focused screen grabs workspace focus', (
    tester,
  ) async {
    const screenA = 'screen-a';
    const screenB = 'screen-b';
    const workspaceA = 'ws-a';
    const workspaceB = 'ws-b';

    final container = ProviderContainer(
      overrides: [
        // Persisted order puts screen B first: the old `screenIds.first`
        // fallback picked it, while the compositor's first output (view 7)
        // renders screen A.
        screenManagerProvider.overrideWithValue(
          ScreenManagerState(screenIds: {screenB, screenA}.lock),
        ),
        connectedMonitorListProvider.overrideWithValue([
          _monitor('DP-1', viewId: 7),
          _monitor('HDMI-1', viewId: 8),
        ]),
        windowManagerProvider.overrideWith(_FakeWindowManager.new),
        focusIndicatorSettingProvider.overrideWithValue(FocusIndicator.border),
        statusBarSettingsProvider.overrideWithValue(statusBarSettingsFallback),
        screenStateProvider.overrideWith(_FixedScreenState.new),
        workspaceStateProvider(
          workspaceA,
        ).overrideWith(_FakeWorkspaceState.new),
        workspaceStateProvider(
          workspaceB,
        ).overrideWith(_FakeWorkspaceState.new),
        appDrawerDesktopEntriesProvider.overrideWithValue(
          const AsyncData(<LocalizedDesktopEntry>[]),
        ),
        browserBookmarksProvider.overrideWithValue(const []),
        browserSearchEngineProvider.overrideWithValue(
          BrowserSearchEngine.duckduckgo,
        ),
        gtkBookmarksProvider.overrideWithBuild((_, _) async => const []),
        activeMonitorIdsProvider.overrideWithValue(const ISetConst({})),
        monitorByViewIdProvider(7).overrideWithValue('DP-1'),
        screenForViewProvider(7).overrideWithValue(screenA),
        monitorByViewIdProvider(8).overrideWithValue('HDMI-1'),
        screenForViewProvider(8).overrideWithValue(screenB),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Material(
            child: Column(
              children: [
                Expanded(
                  child: CurrentScreenId(
                    screenId: screenA,
                    child: WorkspaceWidget(
                      workspaceId: workspaceA,
                      isSelected: true,
                    ),
                  ),
                ),
                Expanded(
                  child: CurrentScreenId(
                    screenId: screenB,
                    child: WorkspaceWidget(
                      workspaceId: workspaceB,
                      isSelected: true,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Both screens mount a selected workspace. Without a platform report the
    // gate uses the first connected monitor (the compositor seeds the pointer
    // on the first output), not the persisted `screenIds.first`.
    expect(_focusedWorkspaceId(), workspaceA);

    // The compositor reports the monitor under the pointer (HDMI, view 8):
    // focus follows it and leaves screen A.
    container.read(platformFocusedViewIdProvider.notifier).set(8);
    await tester.pumpAndSettle();

    expect(_focusedWorkspaceId(), workspaceB);
  });

  testWidgets('the selected tile takes the keyboard back with its monitor', (
    tester,
  ) async {
    const screenA = 'screen-a';
    const screenB = 'screen-b';
    const workspaceA = 'ws-a';
    const workspaceB = 'ws-b';

    final container = ProviderContainer(
      overrides: [
        screenManagerProvider.overrideWithValue(
          ScreenManagerState(screenIds: {screenA, screenB}.lock),
        ),
        connectedMonitorListProvider.overrideWithValue([
          _monitor('DP-1', viewId: 7),
          _monitor('HDMI-1', viewId: 8),
        ]),
        windowManagerProvider.overrideWith(_FakeWindowManager.new),
        focusIndicatorSettingProvider.overrideWithValue(FocusIndicator.border),
        statusBarSettingsProvider.overrideWithValue(statusBarSettingsFallback),
        screenStateProvider.overrideWith(_FixedScreenState.new),
        workspaceStateProvider(
          workspaceA,
        ).overrideWith(_FakeWorkspaceState.new),
        workspaceStateProvider(
          workspaceB,
        ).overrideWith(_FakeWorkspaceState.new),
        appDrawerDesktopEntriesProvider.overrideWithValue(
          const AsyncData(<LocalizedDesktopEntry>[]),
        ),
        browserBookmarksProvider.overrideWithValue(const []),
        browserSearchEngineProvider.overrideWithValue(
          BrowserSearchEngine.duckduckgo,
        ),
        gtkBookmarksProvider.overrideWithBuild((_, _) async => const []),
        activeMonitorIdsProvider.overrideWithValue(const ISetConst({})),
        monitorByViewIdProvider(7).overrideWithValue('DP-1'),
        screenForViewProvider(7).overrideWithValue(screenA),
        monitorByViewIdProvider(8).overrideWithValue('HDMI-1'),
        screenForViewProvider(8).overrideWithValue(screenB),
      ],
    );
    addTearDown(container.dispose);
    container.read(platformFocusedViewIdProvider.notifier).set(7);

    // Each screen sits in a scope of its own, as `ScreenWidget` does.
    final screenScopeA = FocusScopeNode(debugLabel: 'screen A');
    final screenScopeB = FocusScopeNode(debugLabel: 'screen B');
    addTearDown(screenScopeA.dispose);
    addTearDown(screenScopeB.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Material(
            child: Column(
              children: [
                Expanded(
                  child: CurrentScreenId(
                    screenId: screenA,
                    child: FocusScope(
                      node: screenScopeA,
                      child: const WorkspaceWidget(
                        workspaceId: workspaceA,
                        isSelected: true,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: CurrentScreenId(
                    screenId: screenB,
                    child: FocusScope(
                      node: screenScopeB,
                      child: const WorkspaceWidget(
                        workspaceId: workspaceB,
                        isSelected: true,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_focusedWorkspaceId(), workspaceA);
    expect(_focusIsInSearchField(), isTrue);

    // A click on the other monitor hands it the keyboard: the engine parks
    // focus on the root, the newly focused view restores its scope, then
    // the shell learns which monitor is focused.
    void moveKeyboardTo(int viewId, FocusScopeNode screenScope) {
      FocusManager.instance.rootScope.requestScopeFocus();
      screenScope.requestFocus();
      container.read(platformFocusedViewIdProvider.notifier).set(viewId);
    }

    moveKeyboardTo(8, screenScopeB);
    await tester.pumpAndSettle();
    expect(_focusedWorkspaceId(), workspaceB);
    expect(_focusIsInSearchField(), isTrue);

    // Back on the first monitor, the keyboard must reach its selected tile
    // again, not stop at the workspace: there the keys a tile expects (Tab,
    // arrows, Space, Enter) would drive the shell's focus instead.
    moveKeyboardTo(7, screenScopeA);
    await tester.pumpAndSettle();
    expect(_focusedWorkspaceId(), workspaceA);
    expect(_focusIsInSearchField(), isTrue);

    // The overview takes the keyboard while it is shown (the screen's own
    // scope stands in for it); hiding it hands the keyboard back to the
    // selected tile, not just to the workspace.
    container.read(overviewStateProvider(screenA).notifier).toggle();
    screenScopeA.requestScopeFocus();
    await tester.pumpAndSettle();
    expect(_focusIsInSearchField(), isFalse);

    // The keyboard goes to another monitor and back: it returns to the open
    // overview, which the workspace under it must not take it from.
    moveKeyboardTo(8, screenScopeB);
    await tester.pumpAndSettle();
    expect(_focusedWorkspaceId(), workspaceB);
    FocusManager.instance.rootScope.requestScopeFocus();
    screenScopeA.requestScopeFocus();
    container.read(platformFocusedViewIdProvider.notifier).set(7);
    await tester.pumpAndSettle();
    expect(_focusedWorkspaceId(), isNull);

    container.read(overviewStateProvider(screenA).notifier).hide();
    await tester.pumpAndSettle();
    expect(_focusedWorkspaceId(), workspaceA);
    expect(_focusIsInSearchField(), isTrue);

    // A prompt over the screens: its monitor taking the keyboard back gives it
    // to the prompt, and closing it hands it to the selected tile.
    final promptNode = FocusNode(debugLabel: 'prompt');
    addTearDown(promptNode.dispose);
    final context = tester.element(find.byType(WorkspaceWidget).first);
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => Material(
          child: Focus(focusNode: promptNode, child: const Text('')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    promptNode.requestFocus();
    await tester.pumpAndSettle();
    moveKeyboardTo(8, screenScopeB);
    await tester.pumpAndSettle();
    expect(_focusedWorkspaceId(), workspaceB);
    FocusManager.instance.rootScope.requestScopeFocus();
    promptNode.requestFocus();
    container.read(platformFocusedViewIdProvider.notifier).set(7);
    await tester.pumpAndSettle();
    expect(promptNode.hasPrimaryFocus, isTrue);

    Navigator.of(context, rootNavigator: true).pop();
    await tester.pumpAndSettle();
    expect(_focusedWorkspaceId(), workspaceA);
    expect(_focusIsInSearchField(), isTrue);
  });

  testWidgets('crossing into a tile selects it, in a selected workspace only', (
    tester,
  ) async {
    const windowA = ApplicationTileId('a');
    tester.view
      ..physicalSize = const Size(2000, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final isSelected in [true, false]) {
      final container = ProviderContainer(
        overrides: [
          screenManagerProvider.overrideWithValue(
            ScreenManagerState(screenIds: {_screen}.lock),
          ),
          monitorByViewIdProvider(1).overrideWithValue('M'),
          screenForViewProvider(1).overrideWithValue(_screen),
          windowManagerProvider.overrideWith(_FakeWindowManager.new),
          focusFollowsMouseSettingProvider.overrideWithValue(true),
          focusIndicatorSettingProvider.overrideWithValue(
            FocusIndicator.border,
          ),
          statusBarSettingsProvider.overrideWithValue(
            statusBarSettingsFallback,
          ),
          screenStateProvider.overrideWith(_FixedScreenState.new),
          workspaceStateProvider(
            _workspace,
          ).overrideWith(() => _TwoTilesWorkspaceState(windowA)),
          applicationTileStateProvider.overrideWith2((_) => _FakeWindowState()),
          localizedDesktopEntryForIdProvider.overrideWith2(
            (_) => _NoLocalizedEntry(),
          ),
          iconFileFromQueryProvider.overrideWith((ref, query) async => null),
          appDrawerDesktopEntriesProvider.overrideWithValue(
            const AsyncData(<LocalizedDesktopEntry>[]),
          ),
          browserBookmarksProvider.overrideWithValue(const []),
          browserSearchEngineProvider.overrideWithValue(
            BrowserSearchEngine.duckduckgo,
          ),
          gtkBookmarksProvider.overrideWithBuild((_, _) async => const []),
          activeMonitorIdsProvider.overrideWithValue(const ISetConst({})),
        ],
      );
      container.read(platformFocusedViewIdProvider.notifier).set(1);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          key: ValueKey(isSelected),
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: CurrentScreenId(
              screenId: _screen,
              child: Scaffold(
                body: TilesFollowMouse(
                  child: monitor.CurrentMonitorName(
                    name: 'M',
                    child: WorkspaceWidget(
                      workspaceId: _workspace,
                      isSelected: isSelected,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(200, 400));
      await mouse.moveTo(const Offset(201, 400));
      await mouse.moveTo(const Offset(1500, 400));
      expect(
        container.read(workspaceStateProvider(_workspace)).selectedIndex,
        isSelected ? 1 : 0,
      );
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox());
      container.dispose();
    }
  });
}
