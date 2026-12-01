import 'package:material_ui/material_ui.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/screen/model/screen.serializable.dart';

part 'status_notch_geometry.g.dart';

/// The laid-out size of the status notch of a screen, tracked by key once it
/// is painted. The workspace panels hold room for it after their visible tile
/// picker.
@riverpod
class StatusNotchSize extends _$StatusNotchSize {
  @override
  Size build(ScreenId screenId) => Size.zero;

  void set(Size size) {
    if (size != state) state = size;
  }
}
