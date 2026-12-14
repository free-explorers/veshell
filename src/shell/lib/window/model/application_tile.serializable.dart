import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/window/model/resume_context.serializable.dart';
import 'package:shell/window/model/window_base.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';

part 'application_tile.serializable.freezed.dart';
part 'application_tile.serializable.g.dart';

enum DisplayMode { maximized, fullscreen, game, floating }

@freezed
abstract class ApplicationTile extends Window with _$ApplicationTile {
  const factory ApplicationTile({
    required ApplicationTileId windowId,
    required WindowProperties properties,
    MetaWindowId? metaWindowId,
    @Default(false) bool isWaitingForSurface,
    @Default(DisplayMode.maximized) DisplayMode displayMode,
    String? customExec,
    int? pid,
    ResumeContext? resumeContext,
    @Default(false) bool resumeTimedOut,

    /// The state of a tile the shell draws itself (see `NativeApplication`),
    /// or `null` for a tile that shows a Wayland client. A native tile is
    /// never a matching candidate: the only window it holds
    /// ([metaWindowId]) is its application's own, put there by the shell.
    @NativeStateConverter() NativeState? nativeState,

    /// Whether a native tile is open (live) rather than shown as its
    /// placeholder. Runtime-only: cleared on boot, like [metaWindowId].
    @Default(false) bool isNativeOpen,
  }) = _ApplicationTile;

  const ApplicationTile._();

  factory ApplicationTile.fromJson(Map<String, dynamic> json) =>
      _$ApplicationTileFromJson(json);

  /// Whether the shell draws this tile itself.
  bool get isNative => nativeState != null;

  /// Whether the tile can show its window another way than maximized: a
  /// native application is always maximized.
  bool get hasDisplayModes => !isNative;

  /// Whether the tile shows a live window: a Wayland client, or a native
  /// application that is open.
  bool get isOpen => metaWindowId != null || isNativeOpen;
}
