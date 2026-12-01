import 'dart:ui';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/platform/model/request/platform_request.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/shared/util/json_converter/offset.dart';
import 'package:shell/wayland/model/wl_surface.dart';

part 'touch.serializable.freezed.dart';
part 'touch.serializable.g.dart';

/// Gives the client of a surface a touch that landed on it. The compositor
/// sends the client the whole touch itself, its end included.
class TouchDownRequest extends PlatformRequest {
  /// constructor
  const TouchDownRequest({
    required TouchDownMessage super.message,
    super.method = 'touch_down',
  });
}

/// Model for [TouchDownMessage]
@freezed
abstract class TouchDownMessage
    with _$TouchDownMessage
    implements PlatformMessage {
  /// Factory
  factory TouchDownMessage({
    required SurfaceId surfaceId,

    /// The compositor's id of the touch, the device of its pointer events.
    required int touchId,

    /// The surface's origin in global compositor space.
    @OffsetConverter() required Offset globalOffset,
  }) = _TouchDownMessage;

  /// Creates a new [TouchDownMessage] instance from a map.
  ///
  /// This factory constructor is used by the `freezed` package to
  /// deserialize JSON data into a [TouchDownMessage] instance.
  factory TouchDownMessage.fromJson(Map<String, dynamic> json) =>
      _$TouchDownMessageFromJson(json);
}
