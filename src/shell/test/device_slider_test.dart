import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/overview/helm/control_panel/audio/widget/device_slider.dart';
import 'package:shell/settings/provider/state/wheel_scroll_factor_setting.dart';

/// The slider steps through a wheel setting, so it needs a provider scope.
Future<void> pumpInScope(WidgetTester tester, Widget app) => tester.pumpWidget(
  ProviderScope(
    overrides: [wheelScrollFactorSettingProvider.overrideWithValue(1)],
    child: app,
  ),
);

void main() {
  testWidgets('paints the device label at every value', (tester) async {
    for (final value in [0.0, 0.5, 1.0]) {
      await pumpInScope(
        tester,
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                child: DeviceSlider(
                  value: value,
                  label: 'Built-in Audio Analog Stereo',
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('lets the handle reach the track ends', (tester) async {
    await pumpInScope(
      tester,
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: DeviceSlider(
                value: 1,
                label: 'Built-in Audio Analog Stereo',
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    final sliderTheme = tester.widget<SliderTheme>(
      find.descendant(
        of: find.byType(DeviceSlider),
        matching: find.byType(SliderTheme),
      ),
    );
    expect(sliderTheme.data.trackShape!.isRounded, isFalse);
  });

  testWidgets('configures the handle height', (tester) async {
    await pumpInScope(
      tester,
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: DeviceSlider(
                value: 0.5,
                label: 'Built-in Audio Analog Stereo',
                handleHeight: 60,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    final sliderTheme = tester.widget<SliderTheme>(
      find.descendant(
        of: find.byType(DeviceSlider),
        matching: find.byType(SliderTheme),
      ),
    );
    expect(
      sliderTheme.data.thumbSize!.resolve(<WidgetState>{}),
      const Size(4, 60),
    );
    expect(
      sliderTheme.data.thumbShape!.getPreferredSize(true, false),
      const Size(4, 60),
    );
  });

  testWidgets('paints while the handle is pressed', (tester) async {
    await pumpInScope(
      tester,
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: DeviceSlider(
                value: 0.5,
                label: 'Built-in Audio Analog Stereo',
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(Slider)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    await gesture.up();
  });

  testWidgets('renders without a label and while disabled', (tester) async {
    await pumpInScope(
      tester,
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: DeviceSlider(value: 0.5, label: '', onChanged: null),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  group('scrolling sideways', () {
    late List<double> changes;

    Future<void> pumpSlider(
      WidgetTester tester, {
      double value = 0.5,
      TextDirection textDirection = TextDirection.ltr,
    }) {
      changes = [];
      return pumpInScope(
        tester,
        MaterialApp(
          home: Directionality(
            textDirection: textDirection,
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 320,
                  child: DeviceSlider(
                    value: value,
                    label: 'Speakers',
                    onChanged: changes.add,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Future<void> wheel(WidgetTester tester, Offset delta) async {
      final pointer = TestPointer(1, PointerDeviceKind.mouse)
        ..hover(tester.getCenter(find.byType(DeviceSlider)));
      await tester.sendEventToBinding(pointer.scroll(delta));
    }

    testWidgets('moves the handle the way it moves content', (tester) async {
      await pumpSlider(tester);
      // A scroll to the left, natural scrolling's swipe to the right,
      // moves content and the handle to the right.
      await wheel(tester, const Offset(-53, 0));
      expect(changes.single, closeTo(0.55, 1e-9));
    });

    testWidgets('mirrors in a right-to-left layout', (tester) async {
      await pumpSlider(tester, textDirection: TextDirection.rtl);
      await wheel(tester, const Offset(-53, 0));
      expect(changes.single, closeTo(0.45, 1e-9));
    });

    testWidgets('steps from the value it last set', (tester) async {
      // The device has not reported the first step yet.
      await pumpSlider(tester);
      await wheel(tester, const Offset(53, 0));
      await wheel(tester, const Offset(53, 0));
      expect(changes, [closeTo(0.45, 1e-9), closeTo(0.4, 1e-9)]);
    });

    testWidgets('stays within the track', (tester) async {
      await pumpSlider(tester, value: 0.98);
      await wheel(tester, const Offset(-53, 0));
      await wheel(tester, const Offset(-53, 0));
      expect(changes, [1.0]);
    });

    testWidgets('leaves a vertical wheel to the list', (tester) async {
      await pumpSlider(tester);
      await wheel(tester, const Offset(0, 53));
      expect(changes, isEmpty);
    });
  });
}
