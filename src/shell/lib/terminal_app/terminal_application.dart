import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/display_path.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/native_app/widget/directory_input.dart';
import 'package:shell/terminal_app/model/terminal_state.serializable.dart';
import 'package:shell/terminal_app/provider/terminal_controller.dart';
import 'package:shell/terminal_app/widget/terminal_app.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// Terminal, the shell's terminal emulator (see
/// `docs/specifications/terminal.md`).
class TerminalApplication extends NativeApplication<TerminalNativeState> {
  const TerminalApplication();

  static const id = 'veshell.terminal';

  @override
  String get appId => id;

  @override
  String name(AppLocalizations l10n) => l10n.terminal;

  @override
  String keywords(AppLocalizations l10n) => l10n.terminalAppKeywords;

  @override
  String get categories => 'System;TerminalEmulator;';

  @override
  String get iconName => 'veshell-terminal';

  @override
  String get iconAsset => 'assets/native-app-terminal.svg';

  @override
  String get stateKey => 'terminal';

  @override
  TerminalNativeState stateFromJson(Map<String, dynamic> json) =>
      TerminalNativeState.fromJson(json);

  @override
  TerminalNativeState initialState({required String home}) =>
      TerminalNativeState(cwd: home);

  @override
  TerminalNativeState stateForDirectory(String path) =>
      TerminalNativeState(cwd: path);

  /// Its directory, with the home directory spelled `~`.
  @override
  String title(
    TerminalNativeState state,
    AppLocalizations l10n, {
    String? home,
  }) => homeRelativePath(state.cwd, home: home);

  @override
  Widget buildContent(NativeTile tile, TerminalNativeState state) =>
      TerminalApp(
        windowId: tile.windowId,
        state: state,
        focusNode: tile.focusNode,
      );

  @override
  NativePlaceholder placeholder(
    BuildContext context,
    WidgetRef ref,
    ApplicationTileId windowId,
    TerminalNativeState state, {
    required Widget tileIcon,
  }) => NativePlaceholder(
    input: (maxWidth) => DirectoryInput(
      text: title(state, context.l10n, home: Platform.environment['HOME']),
      maxWidth: maxWidth,
      onChanged: (cwd) => ref
          .read(applicationTileStateProvider(windowId).notifier)
          .updateNativeState(TerminalNativeState(cwd: cwd)),
    ),
  );

  /// What it runs, as a window's title would name it.
  @override
  String? liveTitle(WidgetRef ref, ApplicationTileId windowId) =>
      ref.watch(terminalTitleProvider(windowId));

  /// Unless its shell runs a program (a build, ssh, an editor): the tile
  /// asks first, as a client with unsaved changes would.
  @override
  Future<bool> confirmClose(Ref ref, ApplicationTileId windowId) async {
    final controller = ref.read(terminalControllerProvider(windowId));
    final process = await controller.currentForeground();
    if (process != null) {
      controller.closeConfirmation.value = process;
      return false;
    }
    return true;
  }

  /// The shell and what it runs end; the content is saved first.
  @override
  void onClose(Ref ref, ApplicationTileId windowId, TerminalNativeState _) =>
      ref.read(terminalControllerProvider(windowId)).close();

  /// Its content and history go with the tile.
  @override
  void onRemove(Ref ref, ApplicationTileId windowId) {
    ref.read(terminalControllerProvider(windowId)).forget();
    ref.invalidate(terminalControllerProvider(windowId));
  }
}
