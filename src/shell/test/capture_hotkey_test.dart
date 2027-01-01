import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/platform/model/event/platform_event.serializable.dart';
import 'package:shell/platform/model/request/platform_request.dart';
import 'package:shell/platform/model/request/start_capture/start_capture.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/settings/provider/state/hotkeys_setting.dart';
import 'package:shell/shortcut_manager/provider/hotkeys_activator.dart';
import 'package:shell/shortcut_manager/widget/shortcut_manager.dart';

class _PlatformManager extends PlatformManager {
  final requests = <PlatformRequest>[];

  @override
  Raw<Stream<PlatformEvent>> build() => const Stream.empty();

  @override
  Future<void> request(PlatformRequest request) async => requests.add(request);
}

void main() {
  testWidgets(
    'a capture hotkey asks for one capture, however long it is held',
    (tester) async {
      final platform = _PlatformManager();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            platformManagerProvider.overrideWith(() => platform),
            hotkeysSettingProvider.overrideWithValue({
              HotkeysAction.recordArea.actionId: [
                LogicalKeySet(LogicalKeyboardKey.alt, LogicalKeyboardKey.keyR),
              ],
            }),
          ],
          child: const VeshellShortcutManager(
            child: Focus(autofocus: true, child: SizedBox()),
          ),
        ),
      );
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);

      final request = platform.requests.single as StartCaptureRequest;
      expect((request.message! as StartCaptureMessage).record, isTrue);
    },
  );
}
