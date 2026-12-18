import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shell/shared/model/app_shortcut.dart';

/// Files' shortcuts on its entries. Extra modifiers do not stop one
/// (Ctrl+Shift+Z undoes): listed in the order they are tried, Ctrl+Shift+N
/// first.
enum FilesShortcut with AppShortcut {
  newFolder([
    SingleActivator(LogicalKeyboardKey.keyN, control: true, shift: true),
  ]),
  selectAll([SingleActivator(LogicalKeyboardKey.keyA, control: true)]),
  copy([
    SingleActivator(LogicalKeyboardKey.keyC, control: true),
    SingleActivator(LogicalKeyboardKey.insert, control: true),
  ]),
  cut([SingleActivator(LogicalKeyboardKey.keyX, control: true)]),
  paste([
    SingleActivator(LogicalKeyboardKey.keyV, control: true),
    SingleActivator(LogicalKeyboardKey.insert, shift: true),
  ]),
  undo([SingleActivator(LogicalKeyboardKey.keyZ, control: true)]),
  rename([SingleActivator(LogicalKeyboardKey.f2)]),
  trash([SingleActivator(LogicalKeyboardKey.delete)]);

  const FilesShortcut(this.activators);

  @override
  final List<SingleActivator> activators;

  /// The shortcut [event] triggers, if any.
  static FilesShortcut? of(KeyEvent event) =>
      shortcutOf(values, event, extraModifiers: true);
}
