import 'package:flutter/gestures.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/widget/ellipsized_text.dart';

const String _long = '/home/user/Documents/papers/a-rather-long-file-name.pdf';
const ValueKey<String> _iconKey = ValueKey('icon');

/// A tab of [width]: a counting icon, then [text].
Widget _harness(String text, double width) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        child: EllipsizedText(
          text,
          builder: (context, label) => Row(
            children: [
              const _Counter(key: _iconKey),
              Flexible(child: label),
            ],
          ),
        ),
      ),
    ),
  ),
);

/// Shows how many times it was mounted, to tell whether its state survives.
class _Counter extends HookWidget {
  const _Counter({super.key});

  static int mounts = 0;

  @override
  Widget build(BuildContext context) {
    final mount = useMemoized(() => ++mounts);
    return SizedBox(width: 40, child: Text('#$mount'));
  }
}

Future<TestGesture> _mouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  addTearDown(mouse.removePointer);
  await mouse.addPointer(location: const Offset(500, 500));
  return mouse;
}

/// Rests [mouse] on [target] past the hover delay and the fade in.
Future<void> _hover(
  WidgetTester tester,
  TestGesture mouse,
  Finder target,
) async {
  await mouse.moveTo(tester.getCenter(target));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUp(() => _Counter.mounts = 0);

  testWidgets('a cut text shows the whole of it on hover', (tester) async {
    await tester.pumpWidget(_harness(_long, 160));
    expect(find.text(_long), findsOneWidget);

    await _hover(tester, await _mouse(tester), find.text(_long));

    // The tab's own text, and the tooltip's.
    expect(find.text(_long), findsNWidgets(2));
  });

  testWidgets('the whole area, not only the text, shows it', (tester) async {
    await tester.pumpWidget(_harness(_long, 160));

    await _hover(tester, await _mouse(tester), find.byKey(_iconKey));

    expect(find.text(_long), findsNWidgets(2));
  });

  testWidgets('the tooltip waits for the pointer to rest', (tester) async {
    await tester.pumpWidget(_harness(_long, 160));
    final mouse = await _mouse(tester);

    await mouse.moveTo(tester.getCenter(find.text(_long)));
    await tester.pump();
    await tester.pump(EllipsizedText.hoverDelay ~/ 2);
    expect(find.text(_long), findsOneWidget);

    await tester.pump(EllipsizedText.hoverDelay);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(_long), findsNWidgets(2));
  });

  testWidgets('the area keeps its state when the tooltip comes', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_long, 160));
    expect(find.text('#1'), findsOneWidget);

    await _hover(tester, await _mouse(tester), find.text(_long));

    expect(find.text(_long), findsNWidgets(2));
    expect(find.text('#1'), findsOneWidget);
  });

  testWidgets('a text that fits shows no tooltip', (tester) async {
    await tester.pumpWidget(_harness('Okular', 400));

    await _hover(tester, await _mouse(tester), find.text('Okular'));

    expect(find.text('Okular'), findsOneWidget);
  });

  testWidgets('a text cut after a resize shows it on the next hover', (
    tester,
  ) async {
    // Wide enough for the whole text, the icon included.
    tester.view
      ..physicalSize = const Size(2000, 600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final mouse = await _mouse(tester);
    await tester.pumpWidget(_harness(_long, 1800));
    await _hover(tester, mouse, find.text(_long));
    expect(find.text(_long), findsOneWidget);

    await mouse.moveTo(const Offset(500, 500));
    await tester.pumpWidget(_harness(_long, 160));
    await _hover(tester, mouse, find.text(_long));

    expect(find.text(_long), findsNWidgets(2));
  });
}
