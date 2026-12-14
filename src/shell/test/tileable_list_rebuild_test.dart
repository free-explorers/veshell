// The ProviderScope a helper builds here is the root scope handed to
// pumpWidget; the lint only recognises a root scope written inline there.
// ignore_for_file: riverpod_lint/scoped_providers_should_specify_dependencies

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/current_workspace_id.dart';
import 'package:shell/workspace/widget/tileable/application_tile/application_tile.dart';
import 'package:shell/workspace/widget/tileable/tileable.dart';
import 'package:shell/workspace/widget/tileable_list.dart';

int _panelMounts = 0;

/// Counts how often the panel content is inserted. A remount means the item
/// subtree (and with it the pointer's ink ripple) was thrown away.
class _CountingPanel extends StatefulWidget {
  const _CountingPanel({required this.label});

  final String label;

  @override
  State<_CountingPanel> createState() => _CountingPanelState();
}

class _CountingPanelState extends State<_CountingPanel> {
  @override
  void initState() {
    super.initState();
    _panelMounts++;
  }

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: 120, child: Text(widget.label));
}

class _WindowTab extends ApplicationTileable {
  const _WindowTab(ApplicationTileId id)
    : super(windowId: id, isSelected: false);

  @override
  Widget buildPanelWidget(BuildContext context, WidgetRef ref) =>
      _CountingPanel(label: 'tab-${windowId.uuid}');

  @override
  List<Widget> buildMenuChildren(BuildContext context, WidgetRef ref) => [];
}

class _WideTab extends _WindowTab {
  const _WideTab(super.id);

  @override
  Widget buildPanelWidget(BuildContext context, WidgetRef ref) =>
      // 300 px wide on its own, squeezed down to 100.
      Wrap(
        key: ValueKey(windowId.uuid),
        children: const [
          SizedBox(width: 100),
          SizedBox(width: 100),
          SizedBox(width: 100),
        ],
      );
}

/// A tab whose content does not fit in less than 224 px.
class _ControlsTab extends _WindowTab {
  const _ControlsTab(super.id);

  @override
  Widget buildPanelWidget(BuildContext context, WidgetRef ref) => Wrap(
    key: ValueKey(windowId.uuid),
    children: const [SizedBox(width: 224), SizedBox(width: 76)],
  );
}

class _LauncherTab extends Tileable {
  const _LauncherTab() : super(isSelected: false);

  @override
  Widget build(BuildContext context, WidgetRef ref) => const SizedBox.shrink();

  @override
  Widget buildPanelWidget(BuildContext context, WidgetRef ref) =>
      const SizedBox(width: 48, child: Text('launcher'));

  @override
  List<Widget> buildMenuChildren(BuildContext context, WidgetRef ref) => [];
}

class _StaticWorkspace extends WorkspaceState {
  @override
  Workspace build(WorkspaceId workspaceId) => Workspace(
    workspaceId: workspaceId,
    applicationTiles: const IListConst([ApplicationTileId('w1')]),
    selectedIndex: 0,
    visibleLength: 1,
  );
}

Widget _wrap(List<Tileable> tileableList) => ProviderScope(
  overrides: [workspaceStateProvider('ws').overrideWith(_StaticWorkspace.new)],
  child: MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SizedBox(
        width: 600,
        height: 48,
        child: CurrentWorkspaceId(
          workspaceId: 'ws',
          child: TileableListView(tileableList: tileableList),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('a workspace rebuild keeps panel items mounted', (tester) async {
    _panelMounts = 0;
    const window = ApplicationTileId('w1');
    final first = _wrap([const _WindowTab(window), const _LauncherTab()]);
    await tester.pumpWidget(first);
    await tester.pump();
    expect(_panelMounts, 1);

    // Selecting a tileable rebuilds the workspace with fresh `Tileable`
    // instances; the panel item must keep its element (and its ink ripple).
    final second = _wrap([const _WindowTab(window), const _LauncherTab()]);
    await tester.pumpWidget(second);
    await tester.pump();

    expect(_panelMounts, 1);
  });

  testWidgets('tabs squeeze before the list overflows', (tester) async {
    const windows = [
      ApplicationTileId('w1'),
      ApplicationTileId('w2'),
      ApplicationTileId('w3'),
    ];
    await tester.pumpWidget(
      _wrap([
        for (final window in windows) _WideTab(window),
        const _LauncherTab(),
      ]),
    );
    await tester.pumpAndSettle();

    // (600 - 48) / 3
    for (final window in windows) {
      expect(tester.getSize(find.byKey(ValueKey(window.uuid))).width, 184);
    }
    expect(tester.getRect(find.text('launcher')).left, 552);

    // One more tab, past the minimum width, grows in without a jump: the
    // others do not move on the frame it appears.
    final before = tester.getRect(find.byKey(const ValueKey('w3')));
    await tester.pumpWidget(
      _wrap([
        for (final window in windows) _WideTab(window),
        const _WideTab(ApplicationTileId('w4')),
        const _LauncherTab(),
      ]),
    );
    expect(tester.getRect(find.byKey(const ValueKey('w3'))), before);
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('w4'))).width, 180);

    // Closing some gives their room back to the others.
    await tester.pumpWidget(
      _wrap([_WideTab(windows.first), const _LauncherTab()]),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('w1'))).width, 300);
  });

  testWidgets('a squeezed tab grows for its controls, then shrinks back', (
    tester,
  ) async {
    Widget row({required bool controls}) => _wrap([
      if (controls)
        const _ControlsTab(ApplicationTileId('w1'))
      else
        const _WideTab(ApplicationTileId('w1')),
      for (final id in ['w2', 'w3']) _WideTab(ApplicationTileId(id)),
    ]);
    double widthOf(String id) => tester.getSize(find.byKey(ValueKey(id))).width;

    await tester.pumpWidget(row(controls: false));
    await tester.pumpAndSettle();
    expect([widthOf('w1'), widthOf('w2'), widthOf('w3')], [200, 200, 200]);

    await tester.pumpWidget(row(controls: true));
    await tester.pumpAndSettle();
    expect([widthOf('w1'), widthOf('w2'), widthOf('w3')], [224, 188, 188]);

    await tester.pumpWidget(row(controls: false));
    await tester.pumpAndSettle();
    expect([widthOf('w1'), widthOf('w2'), widthOf('w3')], [200, 200, 200]);
  });

  testWidgets('a row that fits never overflows while a tab is added', (
    tester,
  ) async {
    Widget row(int count) => _wrap([
      for (var i = 1; i <= count; i++) _WideTab(ApplicationTileId('w$i')),
      const _LauncherTab(),
    ]);
    await tester.pumpWidget(row(2));
    await tester.pumpAndSettle();

    await tester.pumpWidget(row(3));
    for (var i = 0; i < 20; i++) {
      final launcher = tester.getRect(find.text('launcher'));
      expect(launcher.left, lessThanOrEqualTo(552.01), reason: 'frame $i');
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.getRect(find.text('launcher')).left, 552);
  });
}
