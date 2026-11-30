import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_connection.dart';

part 'wifi_manager_state.freezed.dart';

@freezed
abstract class WifiManagerState with _$WifiManagerState {
  factory WifiManagerState({
    required bool isScanning,

    /// The network being connected to, until it is connected or fails.
    String? connectingSsid,

    /// The network the last request failed on, and why; cleared by the next
    /// request.
    String? failedSsid,
    WifiFailure? failure,
  }) = _WifiManagerState;
}
