import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/widget/browser_placeholder.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

const _windowId = ApplicationTileId('page');

/// A closed Web tile, which keeps what its card gives it.
class _Tile extends ApplicationTileState {
  _Tile(this.page);

  final NativeState page;

  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: 'veshell.browser'),
    source: TileSource.native(state: page),
  );

  @override
  void updateNativeState(NativeState nativeState) => state = state.copyWith(
    source: state.native!.copyWith(state: nativeState),
  );
}

void main() {
  const page = BrowserNativeState(
    url: 'https://a.org/',
    title: 'A',
    description: 'About A',
    icon: '/a.png',
    blockAds: false,
    thirdPartyCookies: true,
  );

  Future<ProviderContainer> show(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [
        applicationTileStateProvider(_windowId).overrideWith(() => _Tile(page)),
        browserSearchEngineProvider.overrideWithValue(
          BrowserSearchEngine.values.first,
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(applicationTileStateProvider(_windowId), (_, _) {});
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: BrowserAddressInput(
              windowId: _windowId,
              state: page,
              maxWidth: 400,
            ),
          ),
        ),
      ),
    );
    return container;
  }

  testWidgets("an address typed on a closed tile's card keeps its choices", (
    tester,
  ) async {
    final container = await show(tester);
    await tester.tap(find.text('https://a.org/'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'https://b.org/');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    final tile = container.read(applicationTileStateProvider(_windowId));
    expect(tile.isOpen, isTrue);
    // Nothing of the page it showed is.
    expect(
      tile.native!.state,
      const BrowserNativeState(
        url: 'https://b.org/',
        blockAds: false,
        thirdPartyCookies: true,
      ),
    );
  });

  testWidgets('emptying the address only makes room for another', (
    tester,
  ) async {
    final calls = <String>[];
    const channel = MethodChannel('platform', JSONMethodCodec());
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final container = await show(tester);
    await tester.tap(find.byTooltip('New address or search'));
    await tester.pump();

    final tile = container.read(applicationTileStateProvider(_windowId));
    expect(tile.isOpen, isFalse);
    expect(
      tile.native!.state,
      const BrowserNativeState(blockAds: false, thirdPartyCookies: true),
    );
    // Its history and its session stay.
    expect(calls, isEmpty);
  });
}
