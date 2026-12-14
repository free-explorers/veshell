import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/files_app/provider/files_tasks.dart';
import 'package:shell/files_app/widget/files_app.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/display_path.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/native_app/widget/directory_input.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// Files, the shell's file manager (see
/// `docs/specifications/file_explorer.md`).
class FilesApplication extends NativeApplication<FilesNativeState> {
  const FilesApplication();

  static const id = 'veshell.files';

  @override
  String get appId => id;

  @override
  String name(AppLocalizations l10n) => l10n.files;

  @override
  String keywords(AppLocalizations l10n) => l10n.filesAppKeywords;

  @override
  String get categories => 'System;FileManager;';

  @override
  String get iconName => 'veshell-files';

  @override
  String get iconAsset => 'assets/native-app-files.svg';

  @override
  String get stateKey => 'files';

  @override
  FilesNativeState stateFromJson(Map<String, dynamic> json) =>
      FilesNativeState.fromJson(json);

  @override
  FilesNativeState initialState({required String home}) =>
      FilesNativeState(path: home);

  @override
  FilesNativeState stateForDirectory(String path) =>
      FilesNativeState(path: path);

  @override
  DefaultApplication get defaultFor => DefaultApplication.fileManager;

  /// A folder, or the folder a file is in, with the file selected.
  @override
  Future<FilesNativeState?> stateForUri(Uri uri, {bool select = false}) async {
    if (!uri.isScheme('file') || uri.host.isNotEmpty) {
      return null;
    }
    final path = p.normalize(uri.toFilePath());
    if (path == '/' || (!select && await FileSystemEntity.isDirectory(path))) {
      return FilesNativeState(path: path);
    }
    return FilesNativeState(path: p.dirname(path), selectedPath: path);
  }

  /// Its folder, with the home directory spelled `~`, the trash's files by
  /// the trash's name, and the Places level by its name.
  @override
  String title(FilesNativeState state, AppLocalizations l10n, {String? home}) =>
      filesTitle(
        state.path,
        home: home,
        trash: (
          path: p.join(homeTrashOf(Platform.environment), 'files'),
          label: l10n.trash,
        ),
        placesLabel: l10n.places,
      );

  @override
  Widget buildContent(NativeTile tile, FilesNativeState state) => FilesApp(
    windowId: tile.windowId,
    state: state,
    focusNode: tile.focusNode,
  );

  @override
  NativePlaceholder placeholder(
    BuildContext context,
    WidgetRef ref,
    ApplicationTileId windowId,
    FilesNativeState state, {
    required Widget tileIcon,
  }) => NativePlaceholder(
    input: (maxWidth) => DirectoryInput(
      text: title(state, context.l10n, home: Platform.environment['HOME']),
      maxWidth: maxWidth,
      onChanged: (path) => ref
          .read(applicationTileStateProvider(windowId).notifier)
          .updateNativeState(FilesNativeState(path: path)),
    ),
  );

  @override
  TabProgress? progress(WidgetRef ref, ApplicationTileId windowId) =>
      ref.watch(filesTasksProvider(windowId).select(filesTaskProgress));
}

/// A Files folder [path] as its tab names it: the Places level by
/// [placesLabel], the trash's files ([trash]) by the trash's name, the home
/// directory ([home]) spelled `~`.
String filesTitle(
  String path, {
  String? home,
  ({String path, String label})? trash,
  String? placesLabel,
}) {
  if (placesLabel != null && isFilesPseudoPath(path)) {
    return placesLabel;
  }
  if (trash != null) {
    if (path == trash.path) {
      return trash.label;
    }
    if (path.startsWith('${trash.path}/')) {
      return '${trash.label}${path.substring(trash.path.length)}';
    }
  }
  return homeRelativePath(path, home: home);
}
