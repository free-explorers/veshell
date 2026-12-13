import 'dart:ui';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/model/monitor_configuration.serializable.dart';
import 'package:shell/monitor/model/screen_configuration.serializable.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/notification/provider/notification_routing.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/workspace/model/workspace.serializable.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

const _mode = Mode(size: Size(1920, 1080), refreshRate: 60000);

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

/// The screen each monitor shows.
const _screenOfMonitor = {'DP-1': 'left', 'HDMI-1': 'right'};

/// The workspaces of each screen; the first is the one shown.
const _workspacesOfScreen = {
  'left': ['ws-1', 'ws-2'],
  'right': ['ws-3'],
};

/// The tiles of each workspace; one is in view, the first.
const _tilesOfWorkspace = {
  'ws-1': ['a', 'b'],
  'ws-2': ['c'],
  'ws-3': ['d', 'e'],
};

class _FixedMonitorConfiguration extends MonitorConfigurationState {
  @override
  MonitorConfiguration build(String monitorId) => MonitorConfiguration(
    screenList: [
      ScreenConfiguration(flex: 1, screenId: _screenOfMonitor[monitorId]!),
    ].lock,
    displayMode: ScreenDisplayMode.splitHorizontal,
  );
}

class _FixedScreenState extends ScreenState {
  @override
  Screen build(ScreenId screenId) => Screen(
    screenId: screenId,
    workspaceList: _workspacesOfScreen[screenId]!.lock,
    selectedIndex: 0,
  );
}

class _FixedWorkspaceState extends WorkspaceState {
  @override
  Workspace build(WorkspaceId workspaceId) => Workspace(
    workspaceId: workspaceId,
    tileableWindowList: _tilesOfWorkspace[workspaceId]!
        .map(PersistentWindowId.new)
        .toIList(),
    selectedIndex: 0,
    visibleLength: 1,
  );
}

void main() {
  test('the tiles in view on every monitor, focused or not', () {
    final container = ProviderContainer(
      overrides: [
        connectedMonitorListProvider.overrideWithValue([
          _monitor('DP-1', viewId: 1),
          _monitor('HDMI-1', viewId: 2),
        ]),
        for (final monitor in _screenOfMonitor.keys)
          monitorConfigurationStateProvider(
            monitor,
          ).overrideWith(_FixedMonitorConfiguration.new),
        for (final screenId in _workspacesOfScreen.keys)
          screenStateProvider(screenId).overrideWith(_FixedScreenState.new),
        for (final workspaceId in _tilesOfWorkspace.keys)
          workspaceStateProvider(
            workspaceId,
          ).overrideWith(_FixedWorkspaceState.new),
      ],
    );
    addTearDown(container.dispose);

    expect(
      container.read(windowIdsInViewProvider),
      {const PersistentWindowId('a'), const PersistentWindowId('d')}.lock,
    );
  });
}
