import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shell/shortcut_manager/model/super_key.dart';

/// Keys a focused application owns even when the shell binds them
/// (`navigation.activate` is Enter by default).
///
/// An application still expects Enter, Space, Escape and the navigation keys
/// to reach it; passing them through is what keeps a focused one usable.
final _applicationOwnedKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.space,
  LogicalKeyboardKey.gameButtonA,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.escape,
  LogicalKeyboardKey.tab,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.pageUp,
  LogicalKeyboardKey.pageDown,
};

/// Whether [event] is a plain key its focused application keeps, whatever the
/// shell binds.
bool isApplicationOwnedKey(KeyEvent event) {
  final keyboard = HardwareKeyboard.instance;
  return _applicationOwnedKeys.contains(event.logicalKey) &&
      !keyboard.isControlPressed &&
      !keyboard.isShiftPressed &&
      !keyboard.isAltPressed &&
      !isSuperKeyPressed(keyboard);
}

/// Whether [event] presses one of the shell's [hotkeys], which win over the
/// focused application: a Wayland client or a native one.
bool isShellHotkey(KeyEvent event, Iterable<ShortcutActivator> hotkeys) =>
    !isApplicationOwnedKey(event) &&
    hotkeys.any(
      (activator) => activator.accepts(event, HardwareKeyboard.instance),
    );
