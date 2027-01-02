import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/screen/model/screen.serializable.dart';

part 'screen_configuration.serializable.freezed.dart';
part 'screen_configuration.serializable.g.dart';

/// One slot of a monitor's split: its main screen, and the screens merged
/// with it, whose workspaces are listed below the main screen's.
///
/// One workspace is shown at a time, the one selected in the [activeId]
/// screen.
@freezed
abstract class ScreenConfiguration with _$ScreenConfiguration {
  const factory ScreenConfiguration({
    required int flex,

    /// The slot's main screen.
    required ScreenId screenId,
    MonitorId? primaryForMonitor,

    /// The screens merged with the main one, in the order they are listed.
    @Default(IListConst<ScreenId>([])) IList<ScreenId> mergedScreenIds,

    /// The screen whose workspace shows; read it through [activeId].
    ScreenId? activeScreenId,
  }) = _ScreenConfiguration;
  const ScreenConfiguration._();

  factory ScreenConfiguration.fromJson(Map<String, dynamic> json) =>
      _$ScreenConfigurationFromJson(json);

  /// Every screen of the slot, the main one first.
  IList<ScreenId> get shownScreenIds => mergedScreenIds.insert(0, screenId);

  bool shows(ScreenId id) => id == screenId || mergedScreenIds.contains(id);

  /// The screen whose workspace shows: the main one until another is chosen.
  ScreenId get activeId {
    final active = activeScreenId;
    return active != null && shows(active) ? active : screenId;
  }

  /// The slot without [id], or `null` when it was its only screen. The first
  /// merged screen takes over from a main one that leaves.
  ScreenConfiguration? without(ScreenId id) {
    if (!shows(id)) return this;
    final left = shownScreenIds.remove(id);
    if (left.isEmpty) return null;
    return copyWith(
      screenId: left.first,
      mergedScreenIds: left.removeAt(0),
      activeScreenId: activeScreenId == id ? null : activeScreenId,
    );
  }

  /// The slot with each of its screens replaced by what [replace] returns.
  ScreenConfiguration mapScreens(ScreenId Function(ScreenId id) replace) =>
      copyWith(
        screenId: replace(screenId),
        mergedScreenIds: mergedScreenIds.map(replace).toIList(),
        activeScreenId: switch (activeScreenId) {
          final active? => replace(active),
          null => null,
        },
      );
}
