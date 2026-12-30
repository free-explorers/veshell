import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shell/capture/util/private_marks.dart';
import 'package:shell/capture/widget/hidden_from_captures.dart';

const _area = HiddenFromCaptures(
  hidden: true,
  child: SizedBox(width: 100, height: 50, child: Placeholder()),
);

void main() {
  final marks = PrivateMarks.instance;

  /// The rects of the frame just painted, in logical pixels.
  List<Rect> rects(WidgetTester tester) => [
    for (final mark in marks.collect())
      Rect.fromLTRB(
        mark.rect.left / tester.view.devicePixelRatio,
        mark.rect.top / tester.view.devicePixelRatio,
        mark.rect.right / tester.view.devicePixelRatio,
        mark.rect.bottom / tester.view.devicePixelRatio,
      ),
  ];

  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(alignment: Alignment.topLeft, child: child),
    ),
  );

  testWidgets('says where a private tile is, in physical pixels', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(
      tester,
      const Padding(padding: EdgeInsets.only(left: 30, top: 20), child: _area),
    );
    expect(marks.collect(), [
      PrivateMark(
        viewId: tester.view.viewId,
        rect: const Rect.fromLTRB(60, 40, 260, 140),
        isLine: false,
      ),
    ]);
  });

  testWidgets('says nothing of what is not private, or not painted', (
    tester,
  ) async {
    for (final child in [
      const HiddenFromCaptures(hidden: false, child: SizedBox.square()),
      const Opacity(opacity: 0, child: _area),
      const Offstage(child: _area),
      const RepaintBoundary(child: Offstage(child: _area)),
    ]) {
      await pump(tester, _area);
      expect(marks.collect(), hasLength(1));
      await pump(tester, child);
      expect(marks.collect(), isEmpty);
    }
  });

  testWidgets('follows the frame it is in as a tile moves', (tester) async {
    Widget at(double x) => Transform.translate(
      offset: Offset(x, 0),
      child: const RepaintBoundary(
        child: Padding(padding: EdgeInsets.only(left: 5), child: _area),
      ),
    );
    await pump(tester, at(10));
    expect(rects(tester), [const Rect.fromLTWH(15, 0, 100, 50)]);
    // Only the transform's layer changes.
    await pump(tester, at(40));
    expect(rects(tester), [const Rect.fromLTWH(45, 0, 100, 50)]);
    await pump(tester, Transform.scale(scale: 0.5, child: _area));
    expect(rects(tester), [const Rect.fromLTWH(25, 12.5, 50, 25)]);
  });

  testWidgets('says what the clips leave in view', (tester) async {
    final controller = ScrollController(initialScrollOffset: 30);
    addTearDown(controller.dispose);
    await pump(
      tester,
      SizedBox(
        width: 200,
        height: 40,
        child: ListView(
          controller: controller,
          children: const [
            Align(alignment: Alignment.topLeft, child: _area),
            SizedBox(height: 500),
          ],
        ),
      ),
    );
    expect(rects(tester), [const Rect.fromLTWH(0, 0, 100, 20)]);
    controller.jumpTo(60);
    await tester.pump();
    expect(rects(tester), isEmpty);
  });

  testWidgets('follows what it is linked to in the same frame', (tester) async {
    final link = LayerLink();
    Widget at(double x) => Stack(
      children: [
        Positioned(
          left: x,
          top: 7,
          child: CompositedTransformTarget(
            link: link,
            child: const SizedBox(width: 10, height: 10),
          ),
        ),
        Positioned(
          left: 0,
          top: 0,
          child: CompositedTransformFollower(
            link: link,
            offset: const Offset(3, 0),
            child: _area,
          ),
        ),
      ],
    );
    await pump(tester, at(20));
    expect(rects(tester), [const Rect.fromLTWH(23, 7, 100, 50)]);
    await pump(tester, at(60));
    // Before the scene is built, as the shell asks.
    expect(rects(tester), [const Rect.fromLTWH(63, 7, 100, 50)]);
  });

  testWidgets('says once what is inside another', (tester) async {
    await pump(
      tester,
      const HiddenFromCaptures(
        hidden: true,
        child: HiddenFromCaptures(
          hidden: true,
          child: Padding(padding: EdgeInsets.all(10), child: _area),
        ),
      ),
    );
    expect(rects(tester), [const Rect.fromLTWH(0, 0, 120, 70)]);
  });

  testWidgets('tells where a picture of a part of the screen has them', (
    tester,
  ) async {
    final key = GlobalKey();
    await pump(
      tester,
      Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _area,
            RepaintBoundary(
              key: key,
              child: const Padding(padding: EdgeInsets.all(8), child: _area),
            ),
          ],
        ),
      ),
    );
    expect(
      marks.within(
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary,
      ),
      [const Rect.fromLTWH(8, 8, 100, 50)],
    );
  });

  testWidgets('reports until the compositor has nothing older', (tester) async {
    final reports = <int>[];
    marks.sink = (marks) => reports.add(marks.length);
    addTearDown(() => marks.sink = null);

    /// The frames of the shell, as `VeshellBinding` has them.
    int frames() {
      var count = 0;
      do {
        marks.onFramePainted();
        count++;
        if (!SchedulerBinding.instance.hasScheduledFrame) {
          break;
        }
        // Consumes the frame asked for.
        SchedulerBinding.instance.handleBeginFrame(null);
        SchedulerBinding.instance.handleDrawFrame();
      } while (count < 20);
      return count;
    }

    await pump(tester, _area);
    expect(frames(), 4);
    expect(reports, [1, 1, 1, 1]);
    reports.clear();

    // Each frame that shows one says so, but asks for no other.
    expect(frames(), 1);
    expect(reports, [1]);
    reports.clear();

    await pump(tester, const SizedBox());
    expect(frames(), 4);
    expect(reports, [0, 0, 0, 0]);
    reports.clear();

    expect(frames(), 1);
    expect(reports, isEmpty);
  });
}
