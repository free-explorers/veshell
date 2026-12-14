import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/settings/provider/state/hotkeys_setting.dart';
import 'package:shell/shortcut_manager/model/screen_shortcuts.dart';
import 'package:shell/shortcut_manager/provider/hotkeys_activator.dart';
import 'package:shell/shortcut_manager/widget/shortcut_manager.dart';

void main() {
  late int toggles;

  Future<void> pumpWithHotkey(
    WidgetTester tester,
    Set<LogicalKeyboardKey> chord,
  ) async {
    toggles = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hotkeysSettingProvider.overrideWithValue({
            HotkeysAction.toggleOverview.actionId: [
              LogicalKeySet.fromSet(chord),
            ],
          }),
        ],
        child: VeshellShortcutManager(
          child: Actions(
            actions: {
              ToggleOverviewIntent: CallbackAction<ToggleOverviewIntent>(
                onInvoke: (_) => toggles++,
              ),
            },
            child: const Focus(autofocus: true, child: SizedBox()),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  // The compositor reports the Super key as `superKey`.
  void dispatchSuper({required bool down}) {
    const physical = PhysicalKeyboardKey.metaLeft;
    const logical = LogicalKeyboardKey.superKey;
    final event = down
        ? const KeyDownEvent(
            physicalKey: physical,
            logicalKey: logical,
            timeStamp: Duration.zero,
          )
        : const KeyUpEvent(
            physicalKey: physical,
            logicalKey: logical,
            timeStamp: Duration.zero,
          );
    HardwareKeyboard.instance.handleKeyEvent(event);
    ServicesBinding.instance.keyEventManager.keyMessageHandler!(
      KeyMessage([event], null),
    );
  }

  testWidgets('its hotkey toggles the overview once, however long it is held', (
    tester,
  ) async {
    await pumpWithHotkey(tester, {
      LogicalKeyboardKey.alt,
      LogicalKeyboardKey.space,
    });

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    expect(toggles, 1);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    expect(toggles, 1);
  });

  testWidgets('a lone Super still toggles the overview', (tester) async {
    await pumpWithHotkey(tester, {
      LogicalKeyboardKey.alt,
      LogicalKeyboardKey.space,
    });

    dispatchSuper(down: true);
    dispatchSuper(down: false);
    expect(toggles, 1);
  });

  testWidgets('a chord ending on Super does not toggle again on its release', (
    tester,
  ) async {
    await pumpWithHotkey(tester, {
      LogicalKeyboardKey.control,
      LogicalKeyboardKey.superKey,
    });

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    dispatchSuper(down: true);
    expect(toggles, 1);
    dispatchSuper(down: false);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(toggles, 1);
  });
}
