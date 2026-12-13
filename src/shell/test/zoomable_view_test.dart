import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_preview/widget/zoomable_view.dart';

Future<void> _pump(WidgetTester tester) async {
  await tester.pumpWidget(
    const MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 300,
          child: ZoomableView(child: SizedBox.square(dimension: 100)),
        ),
      ),
    ),
  );
}

/// The view's transform now.
Matrix4 _transform(WidgetTester tester) => tester
    .widget<InteractiveViewer>(find.byType(InteractiveViewer))
    .transformationController!
    .value;

Future<void> _doubleClick(WidgetTester tester, Offset at) async {
  await tester.tapAt(at);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tapAt(at);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a double click zooms in where it is, and back out', (
    tester,
  ) async {
    await _pump(tester);
    final view = tester.getTopLeft(find.byType(InteractiveViewer));
    const at = Offset(100, 80);

    await _doubleClick(tester, view + at);
    final zoomed = _transform(tester);
    expect(zoomed.getMaxScaleOnAxis(), closeTo(3, 0.01));
    // The point clicked stays under the pointer.
    expect(MatrixUtils.transformPoint(zoomed, at), offsetMoreOrLessEquals(at));

    await _doubleClick(tester, view + at);
    expect(_transform(tester).getMaxScaleOnAxis(), closeTo(1, 0.01));
  });

  testWidgets('the wheel zooms, never out past the whole picture', (
    tester,
  ) async {
    await _pump(tester);
    final center = tester.getCenter(find.byType(InteractiveViewer));
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(center));

    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -100)));
    await tester.pump();
    expect(_transform(tester).getMaxScaleOnAxis(), greaterThan(1));

    for (var i = 0; i < 10; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 200)));
    }
    await tester.pump();
    expect(_transform(tester).getMaxScaleOnAxis(), closeTo(1, 0.01));
  });
}
