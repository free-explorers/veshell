import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';

part 'wheel_scroll_factor_setting.g.dart';

const wheelScrollFactorPath = 'mouseAndTouchpad.wheelScrollFactor';

/// What the compositor multiplies the distance of a wheel notch by.
@riverpod
double wheelScrollFactorSetting(Ref ref) {
  final value = ref.watch(jsonValueByPathProvider(wheelScrollFactorPath));
  return value is num ? value.toDouble() : 1;
}
