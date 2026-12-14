import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/provider/browser_events.dart';

/// Delivers a compositor call on the Browser's channel, as the embedder
/// would.
Future<void> _fromCompositor(String method, Map<String, Object?> args) async {
  const channel = MethodChannel('veshell/browser', JSONMethodCodec());
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the compositor tells the Browser of its pages on its own channel',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final events = <BrowserEvent>[];
      final subscription = container
          .read(browserEventsProvider)
          .listen(events.add);
      addTearDown(subscription.cancel);

      await _fromCompositor('page_changed', {
        'tileId': 'a',
        'page': {'uri': 'https://example.org/', 'title': 'Example'},
      });
      await _fromCompositor('address_requested', {'tileId': 'a'});
      await _fromCompositor('new_tile_requested', {
        'tileId': 'a',
        'url': 'https://example.org/next',
      });
      await _fromCompositor('asked', {
        'tileId': 'a',
        'id': 1,
        'origin': 'https://example.org',
        'popup': false,
        'ask': {
          'kind': 'files',
          'multiple': false,
          'filter': {
            'name': 'Text',
            'patterns': [
              {'kind': 1, 'pattern': 'text/plain'},
            ],
          },
        },
      });
      await _fromCompositor('unknown', {'tileId': 'a'});
      // Nor does one it cannot read stop the others.
      await _fromCompositor('notified', {'tileId': 'a'});
      await _fromCompositor('ask_withdrawn', {'tileId': 'a', 'id': 1});
      await pumpEventQueue();

      expect(events, [
        isA<BrowserPageChangedMessage>()
            .having((event) => event.tileId, 'tileId', 'a')
            .having((event) => event.page.title, 'title', 'Example'),
        isA<BrowserAddressRequestedMessage>(),
        isA<BrowserNewTileRequestedMessage>().having(
          (event) => event.url,
          'url',
          'https://example.org/next',
        ),
        isA<BrowserAskedMessage>().having(
          (event) =>
              (event.ask as BrowserFilesAsk).filter?.patterns.single.kind,
          'pattern kind',
          1,
        ),
        isA<BrowserAskWithdrawnMessage>(),
      ]);
    },
  );
}
