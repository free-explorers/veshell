import 'dart:async';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';

part 'browser_events.g.dart';

final _log = Logger('BrowserEvents');

/// What the compositor tells the shell about the Browser's pages
/// (`src/embedder/browser/`), on its own channel: `veshell/browser`.
@Riverpod(keepAlive: true)
Raw<Stream<BrowserEvent>> browserEvents(Ref ref) {
  const channel = MethodChannel('veshell/browser', JSONMethodCodec());
  final controller = StreamController<BrowserEvent>.broadcast();
  channel.setMethodCallHandler((call) async {
    final BrowserEvent? event;
    try {
      event = _decode(call);
    } on Object catch (error, stackTrace) {
      // The compositor would be told, and nobody else.
      _log.severe('Unreadable ${call.method}', error, stackTrace);
      return;
    }
    if (event == null) {
      _log.warning('Unknown Browser event: ${call.method}');
      return;
    }
    controller.add(event);
  });
  ref.onDispose(() {
    channel.setMethodCallHandler(null);
    unawaited(controller.close());
  });
  return controller.stream;
}

BrowserEvent? _decode(MethodCall call) {
  final arguments = (call.arguments as Map).cast<String, dynamic>();
  return switch (call.method) {
    'page_changed' => BrowserPageChangedMessage.fromJson(arguments),
    'address_requested' => BrowserAddressRequestedMessage.fromJson(arguments),
    'new_tile_requested' => BrowserNewTileRequestedMessage.fromJson(arguments),
    'page_opened' => BrowserPageOpenedMessage.fromJson(arguments),
    'page_closed' => BrowserPageClosedMessage.fromJson(arguments),
    'asked' => BrowserAskedMessage.fromJson(arguments),
    'ask_withdrawn' => BrowserAskWithdrawnMessage.fromJson(arguments),
    'download_changed' => BrowserDownloadChangedMessage.fromJson(arguments),
    'notified' => BrowserNotifiedMessage.fromJson(arguments),
    'notification_closed' => BrowserNotificationClosedMessage.fromJson(
      arguments,
    ),
    'login_field' => BrowserLoginFieldMessage.fromJson(arguments),
    'login_key' => BrowserLoginKeyMessage.fromJson(arguments),
    _ => null,
  };
}
