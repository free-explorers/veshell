import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/widget/files_client_drop.dart';
import 'package:shell/file_explorer/widget/files_drag.dart';

void main() {
  testWidgets('a surface that goes away under the drag gives it back', (
    tester,
  ) async {
    final calls = <String>[];
    const channel = MethodChannel('platform', JSONMethodCodec());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    final showSurface = ValueNotifier(true);
    await tester.pumpWidget(
      ProviderScope(
        // The drag's feedback goes in an overlay.
        child: MaterialApp(
          home: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Draggable<FilesDragData>(
                data: FilesDragData(paths: ['/a'], directory: '/'),
                feedback: SizedBox.square(dimension: 10),
                child: ColoredBox(
                  color: Color(0xFF000000),
                  child: SizedBox.square(dimension: 50),
                ),
              ),
              ValueListenableBuilder(
                valueListenable: showSurface,
                builder: (context, show, _) => show
                    ? const FilesClientDropTarget(
                        child: ColoredBox(
                          color: Color(0xFF000000),
                          child: SizedBox.square(dimension: 50),
                        ),
                      )
                    : const SizedBox.square(dimension: 50),
              ),
            ],
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(25, 25));
    // Past the drag slop, then over the surface.
    for (final x in [35.0, 45.0, 55.0, 65.0, 75.0]) {
      await gesture.moveTo(Offset(x, 25));
      await tester.pump();
    }
    expect(calls, ['start_files_drag']);

    // The client's window closes while the drag is over it.
    showSurface.value = false;
    await tester.pump();
    expect(calls, ['start_files_drag', 'cancel_files_drag']);

    await gesture.up();
    await tester.pump();
    expect(calls, ['start_files_drag', 'cancel_files_drag']);
  });
}
