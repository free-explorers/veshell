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

/// The shortcut of [shortcuts] [event] triggers, if any.
T? shortcutOf<T extends AppShortcut>(List<T> shortcuts, KeyEvent event) {
  final keyboard = HardwareKeyboard.instance;
  for (final shortcut in shortcuts) {
    if (shortcut.activators.any(
      (activator) => activator.accepts(event, keyboard),
    )) {
      return shortcut;
    }
  }
  return null;
}
