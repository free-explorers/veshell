import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/window/model/application_tile.serializable.dart';

part 'launch_options.serializable.freezed.dart';
part 'launch_options.serializable.g.dart';

/// What a workspace's launcher gives the tiles it launches (see
/// `docs/specifications/tile_options.md`).
///
/// A tile gets a copy: changing them later changes no tile.
@freezed
abstract class LaunchOptions with _$LaunchOptions {
  const factory LaunchOptions({
    /// Not for a native application, always maximized.
    @Default(DisplayMode.maximized) DisplayMode displayMode,

    /// See [ApplicationTile.persistent].
    @Default(true) bool persistent,

    /// See [ApplicationTile.private].
    @Default(false) bool private,
  }) = _LaunchOptions;

  factory LaunchOptions.fromJson(Map<String, dynamic> json) =>
      _$LaunchOptionsFromJson(json);
}
