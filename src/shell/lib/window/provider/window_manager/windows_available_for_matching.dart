import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/screen/provider/screen_state.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/persistent_window_state.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'windows_available_for_matching.g.dart';

/// List of windows that are available for matching.
/// So it consider only windows in active screens in active monitors
@Riverpod(keepAlive: true)
List<WindowId> windowsAvailableForMatching(Ref ref) {
  final monitorList = ref.watch(connectedMonitorListProvider);
  final windowList = <WindowId>[];
  for (final monitor in monitorList) {
    final monitorConfiguration = ref.watch(
      monitorConfigurationStateProvider(monitor.name),
    );
    for (final screenConfiguration in monitorConfiguration.screenList) {
      final screen = ref.watchScreen(screenConfiguration.screenId);
      for (final workspaceId in screen.workspaceList) {
        final workspace = ref.watchWorkspace(workspaceId);
        for (final windowId in workspace.tileableWindowList) {
          // A native tile is drawn by the shell: no Wayland window may ever
          // land in it. Being native never changes, so a read is enough.
          if (_isNativeTile(ref, windowId)) {
            continue;
          }
          windowList.add(windowId);
        }
      }
    }
  }

  final ephemeralWindowList = ref
      .watch(windowManagerProvider)
      .windows
      .whereType<EphemeralWindowId>();

  windowList.addAll(ephemeralWindowList);

  return windowList;
}

bool _isNativeTile(Ref ref, WindowId windowId) {
  if (windowId is! PersistentWindowId) {
    return false;
  }
  try {
    return ref.readPersistentWindow(windowId).isNative;
  } on Object {
    // Not restored yet: whatever it is, the matcher skips it until it is,
    // and the list is made again then.
    ref.listenPersistentWindow(
      windowId,
      (_, _) => ref.invalidateSelf(),
      onError: (_, _) {},
    );
    return true;
  }
}
