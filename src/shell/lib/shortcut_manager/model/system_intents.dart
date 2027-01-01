import 'package:material_ui/material_ui.dart';

/// An intent to increaseVolume
class IncreaseVolume extends Intent {
  ///
  const IncreaseVolume();
}

/// An intent to decreaseVolume
class DecreaseVolume extends Intent {
  ///
  const DecreaseVolume();
}

/// An intent to toggleMute
class ToggleMute extends Intent {
  ///
  const ToggleMute();
}

/// An intent to increaseBrightness
class IncreaseBrightness extends Intent {
  ///
  const IncreaseBrightness();
}

/// An intent to decreaseBrightness
class DecreaseBrightness extends Intent {
  ///
  const DecreaseBrightness();
}

/// An intent to toggle the active keyboard layout
class ToggleKeyboardLayout extends Intent {
  ///
  const ToggleKeyboardLayout();
}

/// An intent to lock the session
class LockSessionIntent extends Intent {
  ///
  const LockSessionIntent();
}

/// An intent to list the accounts of the password managers for the window
/// or the page that has the keyboard, to fill its login with one
class FillLoginIntent extends Intent {
  ///
  const FillLoginIntent();
}

/// An intent to show or hide the keys pressed on screen
class ToggleKeyPressesIntent extends Intent {
  ///
  const ToggleKeyPressesIntent();
}

/// An intent to take a screenshot of an area, or to record one
class CaptureIntent extends Intent {
  ///
  const CaptureIntent({required this.record});

  /// Whether the area is recorded.
  final bool record;
}
