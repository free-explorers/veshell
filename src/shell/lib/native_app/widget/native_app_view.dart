import 'package:material_ui/material_ui.dart';
import 'package:shell/native_app/model/native_state.serializable.dart';
import 'package:shell/native_app/model/native_state_summary.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The live content of an open native tile: the application its
/// [nativeState] belongs to, drawn by the shell.
///
/// The application reads and writes its state through the tile
/// (`PersistentWindowState.updateNativeState`), so closing the tile keeps it
/// and reopening resumes exactly there.
class NativeAppView extends StatelessWidget {
  const NativeAppView({
    required this.windowId,
    required this.nativeState,
    required this.focusNode,
    super.key,
  });

  final PersistentWindowId windowId;
  final NativeState nativeState;

  /// The tile's primary focus node: the application takes the keyboard
  /// through it when the tile is selected.
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context) => switch (nativeState) {
    FilesNativeState() => _NativeAppStub(
      focusNode: focusNode,
      summary: nativeStateSummary(nativeState),
    ),
  };
}

/// Stands in for an application whose view is not built yet: it holds the
/// tile's keyboard and names the saved state.
class _NativeAppStub extends StatelessWidget {
  const _NativeAppStub({required this.focusNode, required this.summary});

  final FocusNode focusNode;
  final String summary;

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: focusNode,
    child: ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Center(
        child: Text(summary, style: Theme.of(context).textTheme.headlineSmall),
      ),
    ),
  );
}
