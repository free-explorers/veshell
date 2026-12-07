import 'dart:async';

import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/platform/model/event/platform_event.serializable.dart';
import 'package:shell/platform/model/event/process_info/process_info.serializable.dart';
import 'package:shell/platform/model/request/platform_request.dart';
import 'package:shell/shared/util/logger.dart';

part 'platform_manager.g.dart';

/// Compositor errors that mean the target of a request was torn down before
/// the request arrived. They are expected during window/surface teardown and
/// are safe to drop.
const _goneInteractionCodes = {
  'surface_doesnt_exist',
  'meta_window_doesnt_exist',
  'toplevel_doesnt_exist',
  'x11_surface_doesnt_exist',
};

/// Manager for Wayland interaction
///
/// provide a stream of [PlatformEvent]
/// and a method to send [PlatformRequest]
@Riverpod(keepAlive: true)
class PlatformManager extends _$PlatformManager {
  /// Build the stream of [PlatformEvent]
  @override
  Raw<Stream<PlatformEvent>> build() {
    const channel = MethodChannel('platform', JSONMethodCodec());
    final streamCtroller = StreamController<PlatformEvent>.broadcast();
    channel.setMethodCallHandler((call) async {
      // try catch to be notified of errors since errors occuring
      // in setMethodCallHandler seem to be outside zone
      final event = PlatformEvent.fromJson({
        'method': call.method,
        'message': (call.arguments as Map).cast<String, dynamic>(),
      });
      if (event is CommitSurfaceEvent) {
        final message = event.message;
        geometryLog.fine(
          'platform commit_surface surface=${message.surfaceId} '
          'texture=${message.textureId} buffer=${message.bufferSize} '
          'scale=${message.scale} role=${message.role} '
          'below=${message.subsurfacesBelow} above=${message.subsurfacesAbove}',
        );
      }
      streamCtroller.sink.add(event);
    });

    return streamCtroller.stream;
  }

  /// Send a [PlatformRequest] to the Wayland compositor
  Future<void> request(PlatformRequest request) => requestResult(request);

  /// Sends [request] like [request], and returns what the compositor replied
  /// (`null` for a stale request about a gone window).
  Future<Object?> requestResult(PlatformRequest request) async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    try {
      return await channel.invokeMethod<Object?>(
        request.method,
        request.message?.toJson(),
      );
    } on PlatformException catch (error) {
      // A window can disappear between the shell deciding to send a request
      // and the compositor handling it: a client crash destroys its surface
      // (and unhandled `surface_doesnt_exist` errors used to escape from every
      // fire-and-forget activation/resize/close). The request is stale, not a
      // failure: the next event/render removes the tile's reference.
      if (!_goneInteractionCodes.contains(error.code)) {
        rethrow;
      }
      platformLog.fine(
        '${request.method} dropped for a gone window/surface: '
        '${error.code} ${error.message}',
      );
      return null;
    }
  }

  /// Fetches a fresh `/proc` snapshot for [pid].
  ///
  /// Used by the resume-context poller: cwd and a terminal's shell/foreground
  /// job change while the window lives, without a platform event. Returns null
  /// when the process is gone or the compositor cannot read it.
  Future<ProcessInfoMessage?> fetchProcessInfo(int pid) async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    try {
      final response = await channel.invokeMapMethod<dynamic, dynamic>(
        'get_process_info',
        {'pid': pid},
      );
      if (response == null) {
        return null;
      }
      return ProcessInfoMessage.fromJson(response.cast<String, dynamic>());
    } on PlatformException catch (error) {
      platformLog.fine('get_process_info failed for pid $pid: $error');
      return null;
    }
  }

  /// Makes files the clipboard, copied or [cut], for every file manager:
  /// their [uris] for the clients that paste files, their [paths] for those
  /// that paste text.
  Future<void> setClipboardFiles({
    required List<String> uris,
    required List<String> paths,
    required bool cut,
  }) async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    await channel.invokeMethod<void>('set_clipboard_files', {
      'uris': uris,
      'paths': paths,
      'cut': cut,
    });
  }

  /// Carries the shell's drag of files ([uris], and their [paths] for the
  /// clients that read text) into the client under the pointer, as a drag
  /// and drop of its own. Whether the compositor took it: only a mouse drag
  /// is carried.
  Future<bool> startFilesDrag({
    required List<String> uris,
    required List<String> paths,
  }) async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    final started = await channel.invokeMethod<bool>('start_files_drag', {
      'uris': uris,
      'paths': paths,
      'cut': false,
    });
    return started ?? false;
  }

  /// Drops the carried drag into the client under the pointer.
  Future<void> dropFilesDrag() async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    await channel.invokeMethod<void>('drop_files_drag');
  }

  /// Takes the carried drag back: it left the client.
  Future<void> cancelFilesDrag() async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    await channel.invokeMethod<void>('cancel_files_drag');
  }

  /// The files on the clipboard, copied or cut in the shell or in any
  /// file manager: their URIs, or null when it holds none.
  Future<({List<String> uris, bool cut})?> fetchClipboardFiles() async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    final response = await channel.invokeMapMethod<dynamic, dynamic>(
      'get_clipboard_files',
      const <String, dynamic>{},
    );
    final uris = response?['uris'];
    if (uris is! List) {
      return null;
    }
    return (
      uris: uris.whereType<String>().toList(),
      cut: response?['cut'] == true,
    );
  }

  /// Fetch the environment the compositor exposes to launched applications.
  ///
  /// Tracked launches go through the systemd user manager, which does not
  /// inherit the compositor's environment, so the values must be fetched on
  /// demand and forwarded explicitly.
  Future<Map<String, String>> fetchLaunchEnvironment() async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    final response = await channel.invokeMapMethod<dynamic, dynamic>(
      'get_environment_variables',
      const <String, dynamic>{},
    );
    final variables = response?['environmentVariables'];
    if (variables is! Map) {
      return const {};
    }
    return {
      for (final entry in variables.entries)
        if (entry.value is String) entry.key as String: entry.value as String,
    };
  }

  /// Fetch the keyboard layouts and variants the compositor can compile, read
  /// from libxkbregistry. Each entry has `layout`, `variant`, `brief`,
  /// `description`, `iso639` and `iso3166`.
  Future<List<Map<String, dynamic>>> fetchKeyboardLayouts() async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    final response = await channel.invokeMapMethod<dynamic, dynamic>(
      'get_keyboard_layouts',
      const <String, dynamic>{},
    );
    final layouts = response?['layouts'];
    if (layouts is! List) {
      return const [];
    }
    return [
      for (final layout in layouts)
        if (layout is Map) layout.cast<String, dynamic>(),
    ];
  }

  /// The xkb option groups the compositor can compile, each with its options,
  /// read from libxkbregistry.
  Future<List<Map<String, dynamic>>> fetchKeyboardOptions() async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    final response = await channel.invokeMapMethod<dynamic, dynamic>(
      'get_keyboard_options',
      const <String, dynamic>{},
    );
    final groups = response?['groups'];
    if (groups is! List) {
      return const [];
    }
    return [
      for (final group in groups)
        if (group is Map) group.cast<String, dynamic>(),
    ];
  }

  /// The cursor theme "System default" (an empty `theme.cursorTheme`) draws
  /// with, or `null` when the compositor does not say.
  Future<String?> fetchSystemCursorTheme() async {
    const channel = MethodChannel('platform', JSONMethodCodec());
    final response = await channel.invokeMapMethod<dynamic, dynamic>(
      'get_system_cursor_theme',
      const <String, dynamic>{},
    );
    final theme = response?['theme'];
    return theme is String && theme.isNotEmpty ? theme : null;
  }
}

/// base class for a wayland interaction
/// implemented by [PlatformEvent] and [PlatformRequest]
abstract class PlatformInteraction {
  /// Factory
  const PlatformInteraction({required this.method, required this.message});

  /// interaction Method
  final String method;

  /// interaction Message
  final PlatformMessage? message;
}

/// base class for serializable wayland message
abstract class PlatformMessage {
  /// interaction message need to be serializable
  Map<String, dynamic> toJson();
}
