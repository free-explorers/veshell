import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// One of an application's shortcuts, in an enum of them: the key handler
/// and the menu read the same bindings, so a rebinding is one edit.
mixin AppShortcut on Enum {
  /// The keys that trigger it; the menu shows the first.
  List<SingleActivator> get activators;

  /// What the menu shows.
  SingleActivator get activator => activators.first;
}

/// The shortcut of [shortcuts] [event] triggers, if any: the first whose
/// keys are held exactly or, when [extraModifiers], at least (Shift+Delete
/// trashes as Delete does); the first listed wins.
T? shortcutOf<T extends AppShortcut>(
  List<T> shortcuts,
  KeyEvent event, {
  bool extraModifiers = false,
}) {
  final keyboard = HardwareKeyboard.instance;
  bool holds(SingleActivator activator) => extraModifiers
      ? event.logicalKey == activator.trigger &&
            (!activator.control || keyboard.isControlPressed) &&
            (!activator.shift || keyboard.isShiftPressed) &&
            (!activator.alt || keyboard.isAltPressed) &&
            (!activator.meta || keyboard.isMetaPressed)
      : activator.accepts(event, keyboard);
  for (final shortcut in shortcuts) {
    if (shortcut.activators.any(holds)) {
      return shortcut;
    }
  }
  return null;
}
