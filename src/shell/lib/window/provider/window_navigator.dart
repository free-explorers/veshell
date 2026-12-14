import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/window_navigation.dart';

part 'window_navigator.g.dart';

/// Brings a window into view ([bringWindowIntoView]), for a widget to call.
@Riverpod(keepAlive: true)
void Function(WindowId windowId) windowNavigator(Ref ref) =>
    (windowId) => bringWindowIntoView(ref, windowId);
