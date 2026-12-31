import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/launcher/model/launcher_filter.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/workspace/model/launch_options.serializable.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

part 'workspace.serializable.freezed.dart';
part 'workspace.serializable.g.dart';

@freezed
abstract class Workspace with _$Workspace {
  factory Workspace({
    required WorkspaceId workspaceId,
    // Stored under its former name: tiles were windows then.
    @JsonKey(name: 'tileableWindowList')
    required IList<ApplicationTileId> applicationTiles,
    required int selectedIndex,
    required int visibleLength,
    @Default(0) int firstVisibleIndex,
    WorkspaceCategory? category,
    WorkspaceCategory? forcedCategory,

    /// What its launcher gives the next tile, kept from one launch to the
    /// next.
    @Default(LaunchOptions()) LaunchOptions launchOptions,

    /// What its launcher's grid lists.
    @Default(LauncherFilter.all)
    @JsonKey(unknownEnumValue: LauncherFilter.all)
    LauncherFilter launcherFilter,
  }) = _Workspace;
  Workspace._();

  factory Workspace.fromJson(Map<String, dynamic> json) =>
      _$WorkspaceFromJson(json);
}
