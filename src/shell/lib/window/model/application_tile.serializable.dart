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

/// A tileable that holds an application and, unless it is not [persistent],
/// stays in its workspace while the application is closed (see
/// `docs/specifications/application_tile.md`).
///
/// What it holds is its [source]: a Wayland client or an application the
/// shell draws itself. The rest is the same for both: the tab, the
/// placeholder, the window the tile displays ([metaWindowId]) and its dialogs.
@freezed
abstract class ApplicationTile extends Window with _$ApplicationTile {
  const factory ApplicationTile({
    required ApplicationTileId windowId,
    required WindowProperties properties,
    MetaWindowId? metaWindowId,
    @TileSourceConverter() @Default(TileSource.client()) TileSource source,

    /// Whether the tile stays once its application is closed, and in the next
    /// session. Its own: a tile moved elsewhere keeps it.
    @Default(true) bool persistent,

    /// Whether nothing done in the tile is written down: only its application,
    /// its place and its options are. Its own, as [persistent].
    @Default(false) bool private,
  }) = _ApplicationTile;

  const ApplicationTile._();

  factory ApplicationTile.fromJson(Map<String, dynamic> json) =>
      _$ApplicationTileFromJson(_withPrivacyOfPage(json));

  /// The client the tile holds, or null for a native application.
  ClientSource? get client => switch (source) {
    final ClientSource client => client,
    NativeSource() => null,
  };

  /// The native application the tile holds, or null for a client.
  NativeSource? get native => switch (source) {
    final NativeSource native => native,
    ClientSource() => null,
  };

  /// How the tile shows its window: a native application is always
  /// maximized.
  DisplayMode get displayMode => switch (source) {
    ClientSource(:final displayMode) => displayMode,
    NativeSource() => DisplayMode.maximized,
  };

  /// Whether the tile shows a live application: a window, or a native
  /// application that is open.
  bool get isOpen =>
      metaWindowId != null ||
      switch (source) {
        NativeSource(:final isOpen) => isOpen,
        ClientSource() => false,
      };
}

/// A Web tile saved before the tiles had the option says it in its page's
/// state alone.
Map<String, dynamic> _withPrivacyOfPage(Map<String, dynamic> json) =>
    switch (json) {
      {'private': bool()} => json,
      {'source': {'state': {'private': true}}} => {...json, 'private': true},
      _ => json,
    };

/// What an [ApplicationTile] holds.
@Freezed(unionKey: 'kind')
sealed class TileSource with _$TileSource {
  /// A Wayland client, started from its desktop entry (or [customExec]) and
  /// resumed from what it last ran ([resumeContext]).
  ///
  /// [pid], [isWaitingForSurface] and [resumeTimedOut] follow its launch and
  /// are runtime-only: cleared on boot.
  const factory TileSource.client({
    String? customExec,
    ResumeContext? resumeContext,
    @Default(DisplayMode.maximized) DisplayMode displayMode,
    int? pid,
    @Default(false) bool isWaitingForSurface,
    @Default(false) bool resumeTimedOut,
  }) = ClientSource;

  /// An application the shell draws itself (see `NativeApplication`), kept
  /// on its exact [state] while it is closed. It is never matched against
  /// clients: the only window it holds is its application's own, put there
  /// by the shell.
  ///
  /// [launchedOn] is the bookmark it was launched on, if any: what a private
  /// tile goes back to.
  ///
  /// [isOpen] is runtime-only: cleared on boot.
  const factory TileSource.native({
    @_KnownNativeStateConverter() required NativeState state,
    @NativeStateConverter() NativeState? launchedOn,
    @Default(false) bool isOpen,
  }) = NativeSource;

  factory TileSource.fromJson(Map<String, dynamic> json) =>
      _$TileSourceFromJson(json);
}

/// Reads a [TileSource] back. A native state whose application this shell
/// lacks reads back as a client source: the tile keeps its place and its
/// application id, and resumes like a client would.
class TileSourceConverter
    implements JsonConverter<TileSource, Map<String, dynamic>> {
  const TileSourceConverter();

  @override
  TileSource fromJson(Map<String, dynamic> json) {
    if (json['kind'] == 'native' &&
        const NativeStateConverter().fromJson(json['state']) == null) {
      return const TileSource.client();
    }
    return TileSource.fromJson(json);
  }

  @override
  Map<String, dynamic> toJson(TileSource source) => source.toJson();
}

/// [NativeStateConverter] for a state [TileSourceConverter] checked first.
class _KnownNativeStateConverter
    implements JsonConverter<NativeState, Object?> {
  const _KnownNativeStateConverter();

  @override
  NativeState fromJson(Object? json) =>
      const NativeStateConverter().fromJson(json)!;

  @override
  Object? toJson(NativeState state) =>
      const NativeStateConverter().toJson(state);
}
