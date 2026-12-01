import 'package:defer_pointer/defer_pointer.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_id_per_surface_id.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/provider/monitor_by_name.dart';
import 'package:shell/monitor/widget/current_screen_id.dart';
import 'package:shell/wayland/model/wl_surface.dart';
import 'package:shell/wayland/provider/wl_surface_state.dart';
import 'package:shell/wayland/widget/surface/pointer_listener.dart';
import 'package:shell/wayland/widget/surface/view_input_listener.dart';

const _surfaceId = 7;
const _surfaceSize = Size(200, 150);

class _FixedSurfaceState extends WlSurfaceState {
  @override
  WlSurface build(int surfaceId) => WlSurface(
    surfaceId: surfaceId,
    role: SurfaceRole.xdgToplevel,
    texture: const SurfaceTexture(id: 1, size: _surfaceSize),
    scale: 1,
    subsurfacesBelow: IList(),
    subsurfacesAbove: IList(),
    inputRegion: Offset.zero & _surfaceSize,
  );
}

class _NoMonitor extends MonitorByName {
  @override
  Monitor? build(String monitorName) => null;
}

class _NoMetaWindow extends MetaWindowIdPerSurfaceId {
  @override
  MetaWindowId? build(SurfaceId surfaceId) => null;
}

void main() {
  late List<MethodCall> calls;

  /// A surface at (40, 30), inside a shell drag area.
  Future<void> pumpSurface(WidgetTester tester, {VoidCallback? onDrag}) async {
    calls = [];
    const channel = MethodChannel('platform', JSONMethodCodec());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          wlSurfaceStateProvider(
            _surfaceId,
          ).overrideWith(_FixedSurfaceState.new),
          monitorByNameProvider('M1').overrideWith(_NoMonitor.new),
          metaWindowIdPerSurfaceIdProvider(
            _surfaceId,
          ).overrideWith(_NoMetaWindow.new),
        ],
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: CurrentMonitorName(
            name: 'M1',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (_) => onDrag?.call(),
              child: Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 40, top: 30),
                  child: ActivateSurfaceOnPointerDown(
                    surfaceId: _surfaceId,
                    child: DeferredPointerHandler(
                      child: ViewInputListener(
                        surfaceId: _surfaceId,
                        surfaceSize: _surfaceSize,
                        child: SizedBox.fromSize(size: _surfaceSize),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    calls.clear();
  }

  testWidgets('a touch is claimed once, before the activation', (tester) async {
    await pumpSurface(tester);
    final gesture = await tester.createGesture(pointer: 3);
    await gesture.down(const Offset(60, 50));
    await gesture.moveBy(const Offset(5, 5));
    await gesture.up();
    await tester.pump();

    expect(calls.map((call) => call.method), ['touch_down', 'activate_window']);
    expect(calls.first.arguments, {
      'surfaceId': _surfaceId,
      // The compositor's id, not Flutter's count of pointers.
      'touchId': 0,
      'globalOffset': {'x': 40.0, 'y': 30.0},
    });
    expect((calls.last.arguments as Map)['surfaceId'], _surfaceId);
  });

  testWidgets('a drag on a surface is not the shell drag around it', (
    tester,
  ) async {
    var drags = 0;
    await pumpSurface(tester, onDrag: () => drags++);
    await tester.dragFrom(const Offset(60, 50), const Offset(100, 0));
    await tester.pump();
    expect(drags, 0);

    // The area around the surface still drags.
    await tester.dragFrom(const Offset(300, 300), const Offset(100, 0));
    expect(drags, greaterThan(0));
  });
}
