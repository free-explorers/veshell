import 'package:flutter/widgets.dart';

/// Marks a native application's content: while the keyboard is in it, the
/// shell's hotkeys are tried before any key listener of the application.
///
/// A key normally goes from the focused widget up, so the application's own
/// listeners (a `Focus`, `CallbackShortcuts`, a text field's) would take a
/// hotkey before `VeshellShortcutManager`, which is above them all. Under
/// this, they only get what the shell leaves.
class ShellHotkeysFirst extends InheritedWidget {
  const ShellHotkeysFirst({required super.child, super.key});

  static bool appliesTo(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellHotkeysFirst>() != null;

  @override
  bool updateShouldNotify(ShellHotkeysFirst oldWidget) => false;
}
