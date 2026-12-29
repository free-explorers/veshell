import 'dart:io';

import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/shared/util/own_executable.dart';

part 'file_opener.g.dart';

/// Starts [executable] with [arguments] and reports whether it started.
typedef ProcessStarter =
    Future<bool> Function(String executable, List<String> arguments);

/// Opens files and links with the user's default handler.
@Riverpod(keepAlive: true)
class FileOpener extends _$FileOpener {
  @override
  void build() {}

  /// Opens [path] with the default handler; returns whether a launcher started.
  ///
  /// The window the handler opens shows over the tile of [from], the window
  /// the user opens it from, when given.
  Future<bool> openFile(DirectoryPath path, {MetaWindowId? from}) =>
      openTarget(path.path, from: from);

  /// Opens [target], a path or a link, with the default handler; returns
  /// whether a launcher started. The window the handler opens shows over the
  /// tile of [from], when given: a link followed in a Terminal opens in Web
  /// over the Terminal's tile when Web is the default browser.
  Future<bool> openTarget(String target, {MetaWindowId? from}) async {
    final token = from == null ? null : await _openingToken(from);
    return openFileWithDefaultHandler(
      target,
      startProcess: (executable, arguments) => _startDetached(
        executable,
        arguments,
        environment: token == null ? null : openingEnvironment(token),
      ),
    );
  }

  /// The activation token that says what is started with it opens from
  /// [metaWindowId]; null when there is none, which is no reason not to open.
  Future<String?> _openingToken(MetaWindowId metaWindowId) async {
    try {
      return await const MethodChannel(
        'platform',
        JSONMethodCodec(),
      ).invokeMethod<String>('opening_token', {'metaWindowId': metaWindowId});
    } on PlatformException catch (error) {
      fileExplorerLog.warning('No opening token: $error');
      return null;
    }
  }

  /// Starts a launcher detached from the shell and does not wait for it: the
  /// handler it becomes is an application, not a part of the compositor.
  Future<bool> _startDetached(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) async {
    if (!isInstalled(executable)) {
      fileExplorerLog.info('$executable is not installed');
      return false;
    }
    final command = asApplication([executable, ...arguments]);
    try {
      await Process.start(
        command.first,
        command.skip(1).toList(),
        environment: environment,
        mode: ProcessStartMode.detached,
      );
      return true;
    } on ProcessException catch (error) {
      fileExplorerLog.warning('$executable is unavailable: $error');
      return false;
    }
  }
}

/// What tells an application the activation [token] it is started with.
Map<String, String> openingEnvironment(String token) => {
  'XDG_ACTIVATION_TOKEN': token,
  'DESKTOP_STARTUP_ID': token,
};

/// Opens [target], a path or a link, with `xdg-open`, falling back to
/// `gio open` when `xdg-open` is not installed.
///
/// Returns whether a launcher was started; the launched handler itself is not
/// waited on, so a slow application never blocks the shell.
Future<bool> openFileWithDefaultHandler(
  String target, {
  required ProcessStarter startProcess,
}) async {
  if (await startProcess('xdg-open', [target])) {
    return true;
  }
  if (await startProcess('gio', ['open', target])) {
    return true;
  }
  fileExplorerLog.warning(
    'Neither xdg-open nor gio could be started to open $target',
  );
  return false;
}
