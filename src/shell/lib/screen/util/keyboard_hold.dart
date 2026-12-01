import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/meta_window/model/meta_popup.serializable.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_popup_for_id.dart';
import 'package:shell/meta_window/provider/meta_popup_state.dart';
import 'package:shell/tile_grab/provider/tile_grab_controller.dart';

/// Marks a prompt drawn over the monitor's screens outside of any route (the
/// capture prompts, the lock screen).
class KeyboardPrompt extends InheritedWidget {
  const KeyboardPrompt({required super.child, super.key});

  @override
  bool updateShouldNotify(KeyboardPrompt oldWidget) => false;
}

/// Marks a tile with the windows it shows, whose popups may grab the input.
class TilePopupOwner extends InheritedWidget {
  const TilePopupOwner({
    required this.metaWindowIds,
    required super.child,
    super.key,
  });

  final List<MetaWindowId> metaWindowIds;

  @override
  bool updateShouldNotify(TilePopupOwner oldWidget) => false;
}

/// Whether the keyboard must stay where it is, whatever the pointer enters: a
/// prompt holds it, the window holding it has a menu open, or a tile is held or
/// flying to where it was released.
bool keyboardIsHeld(ProviderContainer container) =>
    promptHoldsKeyboard() ||
    _popupHoldsKeyboard(container) ||
    (container.exists(tileGrabControllerProvider) &&
        container.read(tileGrabControllerProvider) != null);

/// Whether a prompt over the screens holds the keyboard: a dialog or a menu
/// pushed on a monitor's navigator, or a [KeyboardPrompt].
///
/// Not to be called while building.
bool promptHoldsKeyboard() {
  final context = _focusedContext();
  if (context == null) {
    return false;
  }
  if (context.getInheritedWidgetOfExactType<KeyboardPrompt>() != null) {
    return true;
  }
  final route = ModalRoute.of(context);
  return route != null && !route.isFirst;
}

bool _popupHoldsKeyboard(ProviderContainer container) {
  final owner = _focusedContext()
      ?.getInheritedWidgetOfExactType<TilePopupOwner>();
  if (owner == null) {
    return false;
  }
  return owner.metaWindowIds.any(
    (windowId) =>
        container.read(metaPopupForIdProvider(windowId)).any((popupId) {
          try {
            return container.read(metaPopupStateProvider(popupId)).holdsInput;
          } on Object {
            // The popup closed (its state throws by design).
            return false;
          }
        }),
  );
}

BuildContext? _focusedContext() {
  final context = FocusManager.instance.primaryFocus?.context;
  return context != null && context.mounted ? context : null;
}

/// Follows [promptHoldsKeyboard] while [enabled].
bool usePromptHoldsKeyboard({required bool enabled}) {
  final held = useState(false);
  useEffect(() {
    if (!enabled) {
      return null;
    }
    void update() => held.value = promptHoldsKeyboard();
    FocusManager.instance.addListener(update);
    return () => FocusManager.instance.removeListener(update);
  }, [enabled]);
  return enabled && held.value;
}
