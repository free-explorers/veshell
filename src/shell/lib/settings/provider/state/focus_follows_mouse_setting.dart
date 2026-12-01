import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';

part 'focus_follows_mouse_setting.g.dart';

const focusFollowsMousePath = 'mouseAndTouchpad.focusFollowsMouse';

/// Whether the keyboard follows the pointer onto the screen and the tile it
/// enters, instead of waiting for a click. Off by default.
///
/// Kept alive: it is read on every motion of the pointer.
@Riverpod(keepAlive: true)
bool focusFollowsMouseSetting(Ref ref) =>
    ref.watch(jsonValueByPathProvider(focusFollowsMousePath)) == true;
