import 'dart:async';
import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_asks.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_media.dart';
import 'package:shell/browser_app/provider/browser_notifications.dart';
import 'package:shell/browser_app/provider/browser_permissions.dart';
import 'package:shell/browser_app/widget/browser_asks_layer.dart';
import 'package:shell/file_chooser/model/file_chooser_request/file_chooser_request.serializable.dart';
import 'package:shell/file_chooser/provider/file_chooser_request.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/notification/model/notification_close_reason.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/screen/provider/pointer_screen.dart';
import 'package:shell/shared/mpris/model/mpris_manager_state.dart';
import 'package:shell/shared/mpris/model/mpris_playback_status.dart';
import 'package:shell/shared/mpris/model/mpris_player.dart';
import 'package:shell/shared/mpris/provider/mpris_manager.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

const _tile = ApplicationTileId('a');
const _privateTile = ApplicationTileId('private');
const _site = 'https://example.org';

class _FixedTile extends ApplicationTileState {
  @override
  ApplicationTile build(ApplicationTileId windowId) => ApplicationTile(
    windowId: windowId,
    properties: const WindowProperties(appId: 'veshell.browser'),
    source: TileSource.native(
      state: BrowserNativeState(url: _site, private: windowId == _privateTile),
      isOpen: true,
    ),
  );
}

class _Players extends MprisManager {
  @override
  Future<MprisManagerState> build() async =>
      const MprisManagerState(players: IMapConst({}));

  void playing(List<String> busNames) => state = AsyncData(
    MprisManagerState(
      players: {
        for (final name in busNames)
          name: MprisPlayer(
            busName: name,
            playbackStatus: MprisPlaybackStatus.playing,
          ),
      }.lock,
    ),
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late StreamController<BrowserEvent> events;
  late ProviderContainer container;
  late List<MethodCall> calls;

  /// What the pages were answered, by ask.
  Map<int, BrowserAnswer> answers() => {
    for (final call in calls)
      if (call.method == 'browser_answer')
        (call.arguments as Map)['id'] as int: BrowserAnswer.fromJson(
          ((call.arguments as Map)['answer'] as Map).cast(),
        ),
  };

  void ask(BrowserAsk ask, {int id = 1, ApplicationTileId tile = _tile}) =>
      events.add(
        BrowserAskedMessage(
          tileId: tile.uuid,
          id: id,
          origin: _site,
          popup: false,
          ask: ask,
        ),
      );

  setUp(() {
    directory = Directory.systemTemp.createTempSync('veshell_browser_asks_');
    events = StreamController<BrowserEvent>.broadcast(sync: true);
    calls = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('platform', JSONMethodCodec()),
      (call) async {
        calls.add(call);
        return null;
      },
    );
    container = ProviderContainer(
      overrides: [
        persistenceDirectoryProvider.overrideWithValue(directory),
        browserEventsProvider.overrideWithValue(events.stream),
        applicationTileStateProvider.overrideWith2((_) => _FixedTile()),
        mprisManagerProvider.overrideWith(_Players.new),
        placementScreenProvider.overrideWithValue(null),
      ],
    )..listen(browserAsksProvider, (_, _) {});
  });

  tearDown(() {
    container.dispose();
    unawaited(events.close());
    directory.deleteSync(recursive: true);
  });

  const notifications = BrowserAsk.permission(
    permission: BrowserPermission.notifications,
  );

  group('permissions', () {
    test('an answer remembered for the site is given again', () {
      ask(notifications);
      container
          .read(browserAsksProvider.notifier)
          .answer(
            container.read(browserAsksProvider).single,
            const BrowserAnswer(accepted: true),
            remember: true,
          );
      ask(notifications, id: 2);

      expect(container.read(browserAsksProvider), isEmpty);
      expect(answers()[1]!.accepted, isTrue);
      expect(answers()[2]!.accepted, isTrue);

      container.read(browserPermissionsProvider.notifier).forget(_site);
      ask(notifications, id: 3);
      expect(container.read(browserAsksProvider).single.id, 3);
    });

    test('a private page is asked every time', () {
      container
          .read(browserPermissionsProvider.notifier)
          .remember(_site, BrowserPermission.notifications, allowed: true);
      ask(notifications, tile: _privateTile);
      final asked = container.read(browserAsksProvider).single;
      container
          .read(browserAsksProvider.notifier)
          .answer(asked, const BrowserAnswer(), remember: true);

      expect(answers()[1]!.accepted, isFalse);
      expect(
        container
            .read(browserPermissionsProvider)
            .answerFor(_site, BrowserPermission.notifications),
        isTrue,
      );
    });

    test('the camera and the microphone together follow each one', () {
      const both = BrowserPermission.cameraAndMicrophone;
      final permissions = container.read(browserPermissionsProvider.notifier)
        ..remember(_site, BrowserPermission.camera, allowed: true);
      bool? answer() =>
          container.read(browserPermissionsProvider).answerFor(_site, both);

      expect(answer(), isNull);
      permissions.remember(_site, BrowserPermission.microphone, allowed: false);
      expect(answer(), isFalse);
      permissions.remember(_site, both, allowed: true);
      expect(answer(), isTrue);
    });
  });

  test('what a page took back, or a crashed one asked, is dropped', () {
    ask(const BrowserAsk.alert(message: 'One'));
    ask(const BrowserAsk.alert(message: 'Two'), id: 2);
    events.add(BrowserAskWithdrawnMessage(tileId: 'a', id: 1));
    expect(container.read(browserAsksProvider).single.id, 2);

    events.add(
      BrowserPageChangedMessage(
        tileId: 'a',
        page: const BrowserPage(hasCrashed: true),
      ),
    );
    expect(container.read(browserAsksProvider), isEmpty);
    expect(answers(), isEmpty);
  });

  group('files', () {
    const files = BrowserAsk.files(multiple: true);

    test('the file chooser answers with paths', () {
      ask(files);
      final request = container.read(fileChooserRequestProvider)!;
      expect(request.appName, 'example.org');
      expect(request.multiple, isTrue);

      container.read(fileChooserRequestProvider.notifier).approve([
        'file:///home/user/a%20b.txt',
      ]);
      expect(answers()[1]!.files, ['/home/user/a b.txt']);
      // Nothing of it goes to the portal.
      expect(calls.map((call) => call.method), ['browser_answer']);
    });

    test('the chooser closes with the page that asked', () {
      ask(files);
      events.add(BrowserAskWithdrawnMessage(tileId: 'a', id: 1));
      expect(container.read(fileChooserRequestProvider), isNull);
      expect(answers(), isEmpty);
    });

    test('a second request is refused while one is open', () async {
      ask(files);
      ask(files, id: 2);
      await pumpEventQueue();
      expect(answers().keys, [2]);
      expect(answers()[2]!.accepted, isFalse);
      expect(container.read(fileChooserRequestProvider), isNotNull);
    });
  });

  group('saving', () {
    BrowserAsk save(String name) => BrowserAsk.save(name: name, folder: '/');
    FileChooserRequestMessage? chooser() =>
        container.read(fileChooserRequestProvider);
    void approve(String path) => container
        .read(fileChooserRequestProvider.notifier)
        .approve([Uri.file(path).toString()]);

    test('the file chooser says where', () {
      ask(save('a b.pdf'));
      expect(chooser()!.mode, FileChooserMode.save);
      expect(chooser()!.currentName, 'a b.pdf');
      expect(chooser()!.currentFolder, '/');
      approve('/tmp/c d.pdf');
      expect(answers()[1]!.files, ['/tmp/c d.pdf']);

      // The next one starts there.
      ask(save('e.pdf'), id: 2);
      expect(chooser()!.currentFolder, '/tmp');
      container.read(fileChooserRequestProvider.notifier).cancel();
      expect(answers()[2]!.accepted, isFalse);
    });

    test('several wait for their turn', () async {
      ask(save('a'));
      ask(save('b'), id: 2);
      ask(save('c'), id: 3);
      await pumpEventQueue();
      expect(answers(), isEmpty);

      events.add(BrowserAskWithdrawnMessage(tileId: 'a', id: 2));
      approve('/tmp/a');
      await pumpEventQueue();
      expect(chooser()!.currentName, 'c');
      approve('/tmp/c');
      expect(answers().keys, [1, 3]);
    });
  });

  group('notifications', () {
    BrowserNotifiedMessage ping(int id) => BrowserNotifiedMessage(
      tileId: 'a',
      id: id,
      origin: _site,
      title: 'Ping',
      body: 'Body',
    );
    Iterable<Object?> told() => calls
        .where((call) => call.method == 'browser_notification')
        .map((call) => call.arguments);

    setUp(() async {
      await container.read(persistentStorageStateProvider.future);
      container
        ..listen(notificationManagerProvider, (_, _) {})
        ..listen(browserNotificationsProvider, (_, _) {});
    });

    test("a page's is the shell's, from its site", () {
      events.add(ping(7));
      final shown = container
          .read(notificationManagerProvider)
          .notificationMap
          .values
          .single;
      expect(shown.dbusNotification.appName, 'example.org');
      expect(shown.dbusNotification.summary, 'Ping');
      expect(shown.targetWindowId, _tile);
    });

    test('the page is told once when it is opened or dismissed', () async {
      events
        ..add(ping(7))
        ..add(ping(8));
      final manager = container.read(notificationManagerProvider.notifier);
      final ids = container
          .read(notificationManagerProvider)
          .notificationMap
          .keys
          .toList();
      // Its popup expired: it still waits in the history.
      manager.closeNotification(
        ids[0],
        reason: NotificationCloseReason.expired,
      );
      expect(told(), isEmpty);
      manager
        ..openNotification(ids[0])
        ..dismissNotification(ids[1]);
      await pumpEventQueue();

      expect(told(), [
        {'id': 7, 'opened': true},
        {'id': 8, 'opened': false},
      ]);
      // No client knows them.
      expect(
        calls.where((call) => call.method == 'notification_closed'),
        isEmpty,
      );
    });

    test('one the page closes is closed, and the page not told', () async {
      events
        ..add(ping(7))
        ..add(BrowserNotificationClosedMessage(tileId: 'a', id: 7));
      await pumpEventQueue();
      expect(
        container
            .read(notificationManagerProvider)
            .notificationMap
            .values
            .single
            .isClosed,
        isTrue,
      );
      expect(told(), isEmpty);
    });
  });

  test("a player that starts is the page's heard last", () async {
    const prefix = 'org.mpris.MediaPlayer2.org.webkit.app-1';
    container.listen(browserMediaProvider, (_, _) {});
    await container.read(mprisManagerProvider.future);
    final players = container.read(mprisManagerProvider.notifier) as _Players;
    void heard(String tile, {bool isPlaying = true}) => events.add(
      BrowserPageChangedMessage(
        tileId: tile,
        page: BrowserPage(
          isPlayingAudio: isPlaying,
          player: 'org.webkit.app-1',
        ),
      ),
    );
    Map<String, String> tiles() => {
      for (final MapEntry(:key, :value)
          in container.read(browserMediaProvider).entries)
        key: value.uuid,
    };

    players.playing(['org.mpris.MediaPlayer2.other', '$prefix.x']);
    await pumpEventQueue();
    expect(tiles(), isEmpty);
    heard('a');
    expect(tiles(), {'$prefix.x': 'a'});

    heard('b');
    players.playing(['$prefix.x', '$prefix.y']);
    await pumpEventQueue();
    expect(tiles(), {'$prefix.x': 'a', '$prefix.y': 'b'});

    // Paused, it is still the player of its page.
    heard('a', isPlaying: false);
    expect(tiles()['$prefix.x'], 'a');
    players.playing(['$prefix.y']);
    await pumpEventQueue();
    expect(tiles(), {'$prefix.y': 'b'});
  });

  group('the page', () {
    late FocusNode pageFocus;

    Future<void> pumpTile(WidgetTester tester, {bool hasFocus = true}) async {
      pageFocus = FocusNode();
      addTearDown(pageFocus.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: shellLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Focus(
                    focusNode: pageFocus,
                    autofocus: hasFocus,
                    child: const SizedBox.expand(),
                  ),
                  BrowserAsksLayer(windowId: _tile, focusNode: pageFocus),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('is answered from the keyboard, then has it back', (
      tester,
    ) async {
      await pumpTile(tester);
      ask(const BrowserAsk.confirm(message: 'Sure?'));
      await tester.pumpAndSettle();
      expect(find.text('example.org says'), findsOneWidget);
      expect(find.text('Sure?'), findsOneWidget);
      expect(pageFocus.hasPrimaryFocus, isFalse);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(answers()[1]!.accepted, isFalse);
      expect(pageFocus.hasPrimaryFocus, isTrue);
      expect(find.text('Sure?'), findsNothing);
    });

    testWidgets('of another tile does not take the keyboard', (tester) async {
      await pumpTile(tester, hasFocus: false);
      ask(const BrowserAsk.prompt(message: 'Name?', text: 'Ada'));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.focusNode!.hasFocus, isFalse);

      // Its tile gets it.
      pageFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(field.focusNode!.hasFocus, isTrue);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(answers()[1]!.text, 'Ada');
    });

    testWidgets('gets the user name and the password', (tester) async {
      await pumpTile(tester);
      ask(
        const BrowserAsk.auth(
          host: 'example.org',
          realm: 'Library',
          proxy: false,
          retry: true,
          user: '',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sign in to example.org'), findsOneWidget);
      expect(
        find.text('The user name or the password was refused.'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).first, 'ada');
      await tester.enterText(find.byType(TextField).last, 'love');
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(answers()[1]!.text, 'ada');
      expect(answers()[1]!.password, 'love');
    });

    testWidgets('keeps the keyboard while it asks a permission', (
      tester,
    ) async {
      await pumpTile(tester);
      ask(
        const BrowserAsk.permission(permission: BrowserPermission.geolocation),
      );
      await tester.pumpAndSettle();
      expect(pageFocus.hasPrimaryFocus, isTrue);

      await tester.tap(find.text('Remember for this site'));
      await tester.tap(find.text('Deny'));
      await tester.pumpAndSettle();
      expect(answers()[1]!.accepted, isFalse);
      expect(
        container
            .read(browserPermissionsProvider)
            .answerFor(_site, BrowserPermission.geolocation),
        isFalse,
      );
    });

    testWidgets('gets the option chosen in a list', (tester) async {
      await pumpTile(tester);
      BrowserSelectOption option(
        String label, {
        bool group = false,
        bool selected = false,
      }) => BrowserSelectOption(
        label: label,
        enabled: !group,
        group: group,
        child: false,
        selected: selected,
      );
      ask(
        BrowserAsk.select(
          x: 20,
          y: 40,
          width: 300,
          height: 30,
          options: [
            option('One', selected: true),
            option('More', group: true),
            option('Two'),
          ],
        ),
      );
      await tester.pumpAndSettle();
      // Under its field, as wide.
      final first = tester.getRect(find.byType(MenuItemButton).first);
      expect(first.left, 20);
      expect(first.top, greaterThanOrEqualTo(70));
      expect(first.width, greaterThanOrEqualTo(300));

      await tester.tap(find.text('Two'));
      await tester.pumpAndSettle();
      expect(answers()[1]!.accepted, isTrue);
      expect(answers()[1]!.index, 2);
      expect(pageFocus.hasPrimaryFocus, isTrue);
    });

    testWidgets('gets the entry of its menu, or none', (tester) async {
      await pumpTile(tester);
      const menu = BrowserAsk.menu(
        x: 100,
        y: 100,
        entries: [
          BrowserMenuEntry(action: 'copyLink', enabled: true),
          BrowserMenuEntry(action: '', enabled: false),
          BrowserMenuEntry(action: 'reload', enabled: true),
        ],
      );
      ask(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reload'));
      await tester.pumpAndSettle();
      expect(answers()[1]!.text, 'reload');

      ask(menu, id: 2);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(answers()[2]!.accepted, isFalse);
      expect(find.text('Copy link'), findsNothing);
    });
  });
}
