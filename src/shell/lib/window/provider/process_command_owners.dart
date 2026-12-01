import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/platform/model/event/process_info/process_info.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';

part 'process_command_owners.g.dart';

class _Claim {
  _Claim({required this.windowId, required this.metaWindowId, this.command});

  WindowId windowId;

  /// The window the claim was made with, the process's first one.
  final MetaWindowId? metaWindowId;

  /// The command line the claim is for, known from the first capture on. A
  /// different one under the same pid is another process.
  String? command;
}

/// Which tile each process's command line belongs to.
///
/// A command line describes how a process was started, so it only says
/// something about the tile that started it. A single-instance application
/// (Firefox, VS Code) shows the windows of every later launch from its first
/// process: taking that process's arguments for each of its tiles would resume
/// them all as the first one (a plain Firefox tile as the web application that
/// happened to start Firefox).
///
/// The first tile that receives a window of the process is the one that
/// started it: a launch's windows are gathered by its tile before they are
/// redistributed. The launch cgroup cannot tell: a program started from a
/// terminal tile shares that tile's.
@Riverpod(keepAlive: true)
class ProcessCommandOwners extends _$ProcessCommandOwners {
  final _claims = <int, _Claim>{};

  @override
  void build() {}

  /// Records that [windowId] received [metaWindowId], a window of [pid].
  void claim(int pid, WindowId windowId, MetaWindowId metaWindowId) {
    if (pid <= 0 || windowId is DialogWindowId) {
      return;
    }
    _claims.putIfAbsent(
      pid,
      () => _Claim(windowId: windowId, metaWindowId: metaWindowId),
    );
  }

  /// Whether the command line of [info] is the one [windowId], displaying
  /// [metaWindowId], was started with.
  bool owns(
    ProcessInfoMessage info,
    WindowId windowId,
    MetaWindowId? metaWindowId,
  ) {
    final command = info.cmdline.join('\x00');
    final claim = _claims[info.pid];
    if (claim == null || (claim.command != null && claim.command != command)) {
      _claims[info.pid] = _Claim(
        windowId: windowId,
        metaWindowId: metaWindowId,
        command: command,
      );
      return true;
    }
    claim.command = command;
    if (claim.windowId == windowId) {
      return true;
    }
    // The process's first window outlived the tile that received it: it moved
    // to this one (an ephemeral window made persistent).
    if (metaWindowId != null &&
        claim.metaWindowId == metaWindowId &&
        !ref.read(windowManagerProvider).windows.contains(claim.windowId)) {
      claim.windowId = windowId;
      return true;
    }
    return false;
  }
}
