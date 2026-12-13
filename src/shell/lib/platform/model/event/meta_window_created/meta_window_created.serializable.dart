import 'dart:ui';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/shared/util/json_converter/offset.dart';
import 'package:shell/shared/util/json_converter/rect.dart';

part 'meta_window_created.serializable.freezed.dart';
part 'meta_window_created.serializable.g.dart';

/// Model for MetaWindowCreatedMessage
@freezed
sealed class MetaWindowCreatedMessage
    with _$MetaWindowCreatedMessage
    implements PlatformMessage {
  /// Factory
  factory MetaWindowCreatedMessage({
    required String id,
    required int pid,
    required bool mapped,
    required int surfaceId,
    required bool needDecoration,
    required bool gameModeActivated,
    required double scaleRatio,

    /// The Browser tile this window is the page of (see
    /// `docs/specifications/browser.md`).
    String? nativeTile,
    String? appId,
    String? parent,
    String? activatedBy,
    String? displayMode,
    String? title,
    String? windowClass,
    String? startupId,
    @Default(false) bool isFixedSized,
    @Default(false) bool isModal,
    @Default(false) bool isFullscreen,
    @Default(false) bool clientMaximized,
    @Default(false) bool skipTaskbar,
    @Default(false) bool keepOnTop,
    @OffsetIntConverter() Offset? position,
    @Default(false) bool positionExplicit,
    @RectConverter() Rect? viewport,
    @RectConverter() Rect? geometry,
  }) = _MetaWindowCreatedMessage;

  factory MetaWindowCreatedMessage.fromJson(Map<String, dynamic> json) =>
      _$MetaWindowCreatedMessageFromJson(json);
}
