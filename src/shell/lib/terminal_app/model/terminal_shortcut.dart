import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shell/shared/model/app_shortcut.dart';

/// The Terminal's own shortcuts: with Shift, as Ctrl alone belongs to what
/// runs in it.
enum TerminalShortcut with AppShortcut {
  copy([SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true)]),
  paste([
    SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true),
    SingleActivator(LogicalKeyboardKey.insert, shift: true),
  ]),
  selectAll([
    SingleActivator(LogicalKeyboardKey.keyA, control: true, shift: true),
  ]),
  find([SingleActivator(LogicalKeyboardKey.keyF, control: true, shift: true)]),
  pageUp([SingleActivator(LogicalKeyboardKey.pageUp, shift: true)]),
  pageDown([SingleActivator(LogicalKeyboardKey.pageDown, shift: true)]);

  const TerminalShortcut(this.activators);

  @override
  final List<SingleActivator> activators;

  /// The shortcut [event] triggers, if any.
  static TerminalShortcut? of(KeyEvent event) => shortcutOf(values, event);
}
