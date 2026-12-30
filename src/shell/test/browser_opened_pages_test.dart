import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_opened_pages.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_manager_state.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';

const _opener = ApplicationTileId('opener');
const _opened = ApplicationTileId('opened');
const _window = 'window';

class _Manager extends WindowManager {
  _Manager(this.states);

  final Map<ApplicationTileId, NativeState> states;

  @override
  WindowManagerState build() =>
      WindowManagerState(windows: states.keys.toSet().cast<WindowId>().lock);

  @override
  ApplicationTileId createNativeWindow(
    NativeState nativeState, {
    ApplicationTileId? id,
    NativeState? launchedOn,
    bool persistent = true,
    bool private = false,
  }) {
    states[id!] = nativeStateWithPrivacy(nativeState, private: private);
    state = state.copyWith(windows: state.windows.add(id));
    return id;
  }
}

class _Tile extends ApplicationTileState {
  _Tile(this.states, this.closed);

  final Map<ApplicationTileId, NativeState> states;
  final List<ApplicationTileId> closed;

  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: BrowserApplication.id),
    source: TileSource.native(state: states[windowId]!, isOpen: true),
    metaWindowId: windowId == _opener ? _window : null,
    private: true,
  );

  @override
  void closeWindow({bool forceRemove = false}) => closed.add(windowId);
}

/// The opener's window, until it is [gone].
class _Window extends MetaWindowState {
  static bool gone = false;

  @override
  MetaWindow build(String id) => gone
      ? super.build(id)
      : const MetaWindow(
          id: _window,
          pid: 1,
          mapped: true,
          surfaceId: 0,
          needDecoration: false,
          gameModeActivated: false,
          scaleRatio: 1,
          geometry: Rect.fromLTWH(0, 0, 800, 600),
        );
}

void main() {
  const allowed = BrowserNativeState(
    url: 'https://a.org/',
    title: 'A',
    private: true,
    blockAds: false,
    thirdPartyCookies: true,
  );
  late Map<ApplicationTileId, NativeState> states;
  late List<ApplicationTileId> closed;
  late List<MethodCall> calls;
  late StreamController<BrowserEvent> events;

  ProviderContainer start(WidgetTester tester) {
    _Window.gone = false;
    states = {_opener: allowed};
    closed = [];
    calls = [];
    events = StreamController.broadcast(sync: true);
    addTearDown(events.close);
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
    final container = ProviderContainer(
      overrides: [
        browserEventsProvider.overrideWithValue(events.stream),
        windowManagerProvider.overrideWith(() => _Manager(states)),
        applicationTileStateProvider.overrideWith(() => _Tile(states, closed)),
        metaWindowStateProvider(_window).overrideWith(_Window.new),
      ],
    )..listen(browserOpenedPagesProvider, (_, _) {});
    addTearDown(container.dispose);
    return container;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    // The selection of the area is held for a second.
    await tester.pump(const Duration(seconds: 2));
  }

  void open({String by = 'opener'}) => events.add(
    BrowserPageOpenedMessage(
      tileId: by,
      openedTileId: _opened.uuid,
      url: 'https://b.org/',
    ),
  );

  testWidgets("a page's page is a tile over it, set as it is", (tester) async {
    final container = start(tester);
    open();
    await settle(tester);

    expect(container.read(hostedTilesOfProvider(_opener)), [_opened]);
    expect(
      states[_opened],
      const BrowserNativeState(
        url: 'https://b.org/',
        private: true,
        blockAds: false,
        thirdPartyCookies: true,
      ),
    );
    // Its window is asked for even while nothing shows it.
    expect(calls.single.method, 'browser_open');
    expect((calls.single.arguments as Map)['tileId'], _opened.uuid);
  });

  testWidgets('a page opens though its opener closes at once', (tester) async {
    final container = start(tester);
    open();
    await tester.pump();
    _Window.gone = true;
    container.invalidate(metaWindowStateProvider(_window));
    await settle(tester);

    final arguments = calls.single.arguments as Map;
    expect(arguments['tileId'], _opened.uuid);
    expect((arguments['width'], arguments['height']), (800, 600));
  });

  testWidgets('a page whose opener went is closed', (tester) async {
    final container = start(tester);
    open(by: 'gone');
    await settle(tester);

    expect(container.read(hostedTilesProvider), isEmpty);
    expect(calls.single.method, 'browser_close');
  });

  testWidgets('a page that closes itself closes its tile', (tester) async {
    start(tester);
    events
      ..add(BrowserPageClosedMessage(tileId: _opener.uuid))
      ..add(BrowserPageClosedMessage(tileId: 'gone'));
    await settle(tester);

    expect(closed, [_opener]);
  });
}
