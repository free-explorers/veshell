import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'touch_seen.g.dart';

/// Whether the screen was touched in this session: what only a touchscreen
/// needs is then worth showing.
@Riverpod(keepAlive: true)
class TouchSeen extends _$TouchSeen {
  @override
  bool build() => false;

  void set() => state = true;
}
