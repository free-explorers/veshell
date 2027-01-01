import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/platform/model/request/platform_request.dart';
import 'package:shell/platform/provider/platform_manager.dart';

part 'start_capture.serializable.freezed.dart';
part 'start_capture.serializable.g.dart';

/// Asks the compositor for what its Print key does: selecting an area to take
/// a screenshot of, or to record, or stopping the recording that runs.
class StartCaptureRequest extends PlatformRequest {
  /// constructor
  const StartCaptureRequest({
    required StartCaptureMessage super.message,
    super.method = 'start_capture',
  });
}

/// Model for [StartCaptureMessage]
@freezed
abstract class StartCaptureMessage
    with _$StartCaptureMessage
    implements PlatformMessage {
  /// Factory
  factory StartCaptureMessage({required bool record}) = _StartCaptureMessage;

  /// Creates a new [StartCaptureMessage] instance from a map.
  ///
  /// This constructor is used by the `json_serializable` package to
  /// deserialize JSON data into a [StartCaptureMessage] instance.
  factory StartCaptureMessage.fromJson(Map<String, dynamic> json) =>
      _$StartCaptureMessageFromJson(json);
}
