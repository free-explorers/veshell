import 'package:material_ui/material_ui.dart';
import 'package:shell/files_app/widget/files_app.dart';
import 'package:shell/native_app/model/native_state.serializable.dart';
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
    final FilesNativeState state => FilesApp(
      windowId: windowId,
      state: state,
      focusNode: focusNode,
    ),
  };
}
