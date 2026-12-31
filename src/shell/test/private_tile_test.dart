import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/capture/provider/private_windows.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/launcher/provider/launcher_items.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/meta_window/provider/meta_window_window_map.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/notification/model/dbus_notification.serializable.dart';
import 'package:shell/notification/model/notification_close_reason.dart';
import 'package:shell/notification/model/notification_hints.serializable.dart';
import 'package:shell/notification/model/notification_received/notification_received.serializable.dart';
import 'package:shell/notification/provider/notification_channel.dart';
import 'package:shell/notification/provider/notification_list.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/notification/provider/notification_read_tracker.dart';
import 'package:shell/notification/provider/notification_routing.dart';
import 'package:shell/platform/model/event/platform_event.serializable.dart';
import 'package:shell/platform/model/event/process_info/process_info.serializable.dart';
import 'package:shell/platform/model/request/platform_request.dart';
import 'package:shell/platform/model/request/window_preview/window_preview.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/screen/provider/pointer_screen.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/util/file.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/systemd/provider/session_guard.dart';
import 'package:shell/terminal_app/model/terminal_state.serializable.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/dialog_window.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_preview_path.dart';
import 'package:shell/window/model/window_properties.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';
import 'package:shell/window/provider/window_navigator.dart';
import 'package:shell/window/provider/window_preview_image.dart';
import 'package:shell/window/util/private_process.dart';
import 'package:shell/window/widget/application_tile_tab.dart';
import 'package:shell/workspace/provider/window_workspace_map.dart';
import 'package:shell/workspace/provider/workspace_state.dart';

import 'support/finders.dart';

const _tile = ApplicationTileId('a');
const _window = 'meta-1';
const _dialogWindow = 'meta-2';

/// What the tiles do here that must not be found on disk.
const _secret = 'SECRET';

class _FakeAppLaunch extends AppLaunch {
  @override
  void build() {}

  @override
  void cancelPendingLaunch(WindowId windowId) {}

  @override
  bool hasLiveLaunch(WindowId windowId) => false;
}

class _FakePlatformManager extends PlatformManager {
  final requests = <PlatformRequest>[];
  final events = StreamController<PlatformEvent>.broadcast(sync: true);

  @override
  Stream<PlatformEvent> build() => events.stream;

  @override
  Future<void> request(PlatformRequest request) async => requests.add(request);
}

class _FakeMetaWindow extends MetaWindowState {
  @override
  MetaWindow build(String id) => MetaWindow(
    id: id,
    pid: 1,
    mapped: true,
    surfaceId: 0,
    needDecoration: true,
    gameModeActivated: false,
    scaleRatio: 1,
    title: _secret,
  );
}

class _WorkspaceMap extends WindowWorkspaceMap {
  @override
  IMap<WindowId, WorkspaceId> build() =>
      <WindowId, WorkspaceId>{_tile: 'ws'}.lock;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Directory previews;
  late _FakePlatformManager platform;
  late List<MethodCall> calls;
  late StreamController<BrowserEvent> events;
  late ProviderContainer container;
  var displayed = const <ApplicationTileId>{};
  final shownInView = <WindowId>[];

  Future<ProviderContainer> start() async {
    platform = _FakePlatformManager();
    events = StreamController.broadcast(sync: true);
    addTearDown(events.close);
    final container = ProviderContainer(
      overrides: [
        persistenceDirectoryProvider.overrideWithValue(directory),
        windowPreviewDirectoryProvider.overrideWithValue(previews),
        prepareForShutdownSignalsProvider.overrideWith(
          (ref) => const Stream<bool>.empty(),
        ),
        appLaunchProvider.overrideWith(_FakeAppLaunch.new),
        browserEventsProvider.overrideWithValue(events.stream),
        platformManagerProvider.overrideWith(() => platform),
        placementScreenProvider.overrideWithValue(null),
        windowNavigatorProvider.overrideWithValue(shownInView.add),
        focusedWorkspaceIdProvider.overrideWithValue('ws'),
        displayedWindowIdsProvider.overrideWith((ref) => displayed.lock),
        windowWorkspaceMapProvider.overrideWith(_WorkspaceMap.new),
        launcherItemsProvider.overrideWithValue(const IListConst([])),
        browserSearchEngineProvider.overrideWithValue(
          BrowserSearchEngine.values.first,
        ),
        metaWindowStateProvider(_window).overrideWith(_FakeMetaWindow.new),
        metaWindowStateProvider(
          _dialogWindow,
        ).overrideWith(_FakeMetaWindow.new),
      ],
    );
    addTearDown(() async {
      await flushPendingWrites();
      container.dispose();
      await flushPendingWrites();
    });
    await container.read(persistentStorageStateProvider.future);
    container.listen(sessionGuardProvider, (_, _) {});
    return container;
  }

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('veshell_private_tile_');
    previews = Directory('${directory.path}/previews')..createSync();
    addTearDown(() => directory.deleteSync(recursive: true));
    calls = [];
    displayed = const {};
    shownInView.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('platform', JSONMethodCodec()),
      (call) async {
        calls.add(call);
        return null;
      },
    );
    container = await start();
  });

  /// Whether each request bound a preview, or unbound it.
  Iterable<bool> attached() => platform.requests
      .whereType<WindowPreviewRequest>()
      .map((request) => (request.message as WindowPreviewMessage).attach);

  ApplicationTileState notifierOf(ApplicationTileId id) =>
      container.read(applicationTileStateProvider(id).notifier);
  ApplicationTile tileOf(ApplicationTileId id) =>
      container.read(applicationTileStateProvider(id));

  /// What is on disk of tile [id].
  Future<ApplicationTile> saved(ApplicationTileId id) async {
    await flushPendingWrites();
    final json =
        jsonDecode(
              File(
                '${directory.path}/${applicationTileStorageKey(id)}.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    return ApplicationTile.fromJson(
      (json['data'] ?? json) as Map<String, dynamic>,
    );
  }

  /// Everything on disk.
  Future<String> disk() async {
    await flushPendingWrites();
    return directory
        .listSync(recursive: true)
        .whereType<File>()
        .map((file) => file.readAsStringSync())
        .join('\n');
  }

  ApplicationTileId native(
    NativeState state, {
    NativeState? launchedOn,
    bool private = true,
  }) => container
      .read(windowManagerProvider.notifier)
      .createNativeWindow(
        state,
        id: _tile,
        launchedOn: launchedOn,
        private: private,
      );

  group("an application's private tile", () {
    ProcessInfoMessage process() => ProcessInfoMessage(
      pid: 1,
      cwd: '/$_secret',
      cmdline: ['/usr/bin/app', '/$_secret/file'],
      exe: '/usr/bin/app',
    );

    ApplicationTileState open({bool private = true}) {
      final notifier = notifierOf(_tile)
        ..initialize(
          ApplicationTile(
            windowId: _tile,
            properties: const WindowProperties(appId: 'app', title: 'App'),
            source: const TileSource.client(customExec: 'app --option'),
            private: private,
          ),
        );
      return notifier
        ..addMetaWindow(_window)
        ..onMetaWindowDisplayedPropertiesChanged(
          container.read(metaWindowStateProvider(_window)),
        )
        ..captureResumeContext(process());
    }

    test('writes its application and options only', () async {
      open();
      expect(tileOf(_tile).properties.title, _secret);
      expect(await disk(), isNot(contains(_secret)));
      final tile = await saved(_tile);
      expect(tile.properties.appId, 'app');
      expect(tile.private, isTrue);
      expect(tile.client!.customExec, 'app --option');
      expect(tile.client!.resumeContext, isNull);
    });

    test('is private in the next session', () async {
      open();
      await flushPendingWrites();
      container = await start();
      final tile = tileOf(_tile);
      expect(tile.private, isTrue);
      expect(tile.properties.appId, 'app');
      expect(tile.properties.title, isNull);
    });

    test('forgets what it showed as it closes', () {
      open().onMetaWindowRemoved(_window);
      expect(tileOf(_tile).properties.title, isNull);
      expect(tileOf(_tile).client!.resumeContext, isNull);
    });

    test('made private, erases what was saved', () async {
      final tile = open(private: false);
      expect(await disk(), contains(_secret));
      final files = [
        File(windowPreviewPath(_tile, previews)),
        File(windowPreviewLayoutPath(_tile, previews)),
      ];
      for (final file in files) {
        file.writeAsStringSync(_secret);
      }
      platform.requests.clear();

      tile.setPrivate(private: true);
      await pumpEventQueue();

      expect(files.where((file) => file.existsSync()), isEmpty);
      expect(await disk(), isNot(contains(_secret)));
      expect(attached().single, isFalse);
      // As before, for the user.
      expect(tileOf(_tile).properties.title, _secret);
    });

    test('private no more, is saved from there', () async {
      final tile = open();
      platform.requests.clear();
      tile.setPrivate(private: false);
      await pumpEventQueue();

      expect(attached().single, isTrue);
      // What it shows now; not what its process was when it was private.
      final now = await saved(_tile);
      expect(now.properties.title, _secret);
      expect(now.client!.resumeContext, isNull);
      tile.captureResumeContext(process());
      expect((await saved(_tile)).client!.resumeContext, isNotNull);
    });
  });

  group("a native application's private tile", () {
    test('goes back to the folder it was launched on', () async {
      const bookmark = TerminalNativeState(cwd: '/work');
      native(bookmark, launchedOn: bookmark);
      final tile = notifierOf(_tile)
        ..updateNativeState(const TerminalNativeState(cwd: '/$_secret'));

      expect((await saved(_tile)).native!.state, bookmark);
      expect(await disk(), isNot(contains(_secret)));

      tile.confirmNativeClose();
      expect(tileOf(_tile).native!.state, bookmark);
    });

    test('else to its first screen', () async {
      native(const FilesNativeState(path: '/$_secret'));

      final state = (await saved(_tile)).native!.state as FilesNativeState;
      expect(state.path, Platform.environment['HOME']);
      expect(await disk(), isNot(contains(_secret)));
    });

    test('is kept where it was once private no more', () async {
      const folder = FilesNativeState(path: '/shown');
      native(folder);
      notifierOf(_tile).setPrivate(private: false);
      expect((await saved(_tile)).native!.state, folder);
    });
  });

  group('a private Web tile', () {
    const page = BrowserNativeState(
      url: 'https://$_secret.org/',
      title: _secret,
      favicon: '/$_secret.png',
    );

    test('keeps no page, but the bookmark it was launched on', () async {
      native(page);
      expect(tileOf(_tile).native!.state, page.copyWith(private: true));
      expect(
        (await saved(_tile)).native!.state,
        const BrowserNativeState(private: true),
      );
      expect(await disk(), isNot(contains(_secret)));
    });

    test('is private whatever its page says', () {
      native(page);
      notifierOf(_tile).updateNativeState(page);
      expect(
        (tileOf(_tile).native!.state as BrowserNativeState).private,
        isTrue,
      );
    });

    test('tells its page, both ways', () async {
      native(page, private: false);
      notifierOf(_tile)
        ..setPrivate(private: true)
        // Nothing changes.
        ..setPrivate(private: true)
        ..setPrivate(private: false);
      await pumpEventQueue();
      expect(
        calls
            .where((call) => call.method == 'browser_private')
            .map((call) => (call.arguments as Map)['private']),
        [true, false],
      );
      expect((await saved(_tile)).native!.state, page);
    });

    test('saved before the tiles had the option, is private', () {
      final json =
          jsonDecode(
                jsonEncode(
                  ApplicationTile(
                    windowId: _tile,
                    properties: const WindowProperties(
                      appId: BrowserApplication.id,
                    ),
                    source: TileSource.native(
                      state: page.copyWith(private: true),
                    ),
                  ),
                ),
              )
              as Map<String, dynamic>;
      // Said by the tile, that is what counts.
      expect(ApplicationTile.fromJson(json).private, isFalse);
      expect(
        ApplicationTile.fromJson({...json}..remove('private')).private,
        isTrue,
      );
    });
  });

  group('notifications', () {
    NotificationManager manager() =>
        container.read(notificationManagerProvider.notifier);
    int notify() => manager().addFromTile(
      _tile,
      appName: 'example.org',
      summary: _secret,
      onClosed: ({required opened}) {},
    );
    Iterable<int> known() =>
        container.read(notificationManagerProvider).notificationMap.keys;

    setUp(() {
      container
        ..listen(notificationManagerProvider, (_, _) {})
        ..listen(notificationListProvider, (_, _) {});
    });

    test("a private tile's leaves with its popup, unwritten", () async {
      native(const BrowserNativeState());
      final id = notify();
      expect(known(), [id]);
      expect(container.read(notificationListProvider), isEmpty);
      expect(await disk(), isNot(contains(_secret)));

      manager().closeNotification(id, reason: NotificationCloseReason.expired);
      await pumpEventQueue();
      expect(known(), isEmpty);
    });

    test('leave the history as the tile becomes private', () async {
      native(const BrowserNativeState(), private: false);
      final id = notify();
      manager().closeNotification(id, reason: NotificationCloseReason.expired);
      await pumpEventQueue();
      expect(container.read(notificationListProvider), hasLength(1));
      expect(await disk(), contains(_secret));

      notifierOf(_tile).setPrivate(private: true);
      await pumpEventQueue();
      expect(known(), isEmpty);
      expect(await disk(), isNot(contains(_secret)));
    });

    test("those of its process do too, another's stay", () async {
      notifierOf(_tile).initialize(
        const ApplicationTile(
          windowId: _tile,
          properties: WindowProperties(appId: 'app', pid: 1),
          metaWindowId: _window,
          source: TileSource.client(),
        ),
      );
      for (final pid in [1, 2]) {
        platform.events.add(
          NotificationReceivedEvent(
            method: 'notification_received',
            message: NotificationReceivedMessage(
              callToken: pid,
              notification: DbusNotification(
                pid: pid,
                appName: 'app',
                replacesId: 0,
                appIcon: '',
                summary: 'From $pid',
                body: '',
                actions: const [],
                hints: const NotificationHints(),
                expireTimeout: -1,
              ),
            ),
          ),
        );
      }
      await pumpEventQueue();
      expect(known(), hasLength(2));
      notifierOf(_tile).setPrivate(private: true);
      expect(
        container
            .read(notificationManagerProvider)
            .notificationMap
            .values
            .map((notification) => notification.dbusNotification.pid),
        [2],
      );
    });

    test("a displayed private tile's has a popup, until it is read", () async {
      displayed = {_tile};
      container.listen(notificationReadTrackerProvider, (_, _) {});
      final channel = notificationChannelProvider(
        windowNotificationChannel(_tile),
      );
      container.listen(channel, (_, _) {});
      native(const BrowserNativeState());
      final id = notify();
      await pumpEventQueue();
      expect(container.read(channel), hasLength(1));
      // Another one comes: the first is not taken as read.
      notify();
      await pumpEventQueue();
      expect(container.read(channel), hasLength(2));

      manager().dismissNotification(id);
      await pumpEventQueue();
      expect(container.read(channel), hasLength(1));
      expect(known(), isNot(contains(id)));
    });
  });

  group('Captures', () {
    const dialog = DialogWindowId('d');

    setUp(() {
      notifierOf(_tile).initialize(
        const ApplicationTile(
          windowId: _tile,
          properties: WindowProperties(appId: 'app', pid: 1),
          metaWindowId: _window,
          source: TileSource.client(),
        ),
      );
      container
          .read(dialogWindowStateProvider(dialog).notifier)
          .initialize(
            const DialogWindow(
              windowId: dialog,
              properties: WindowProperties(appId: 'app'),
              metaWindowId: _dialogWindow,
              parentWindowId: _tile,
            ),
          );
      container.read(metaWindowWindowMapProvider.notifier)
        ..set(_window, _tile)
        ..set(_dialogWindow, dialog);
    });

    test('hide the windows of a private tile, its dialogs too', () async {
      container.listen(privateWindowsProvider, (_, _) {});
      expect(container.read(privateWindowsProvider), isEmpty);
      notifierOf(_tile).setPrivate(private: true);
      await pumpEventQueue();
      expect(
        container.read(privateWindowsProvider),
        {_window, _dialogWindow}.lock,
      );
      notifierOf(_tile).setPrivate(private: false);
      await pumpEventQueue();
      expect(container.read(privateWindowsProvider), isEmpty);
    });

    test('hide a further window of its process', () {
      bool runs(int pid) => container.read(
        Provider((ref) => ref.runsPrivateTile(const [_tile, dialog], pid)),
      );
      expect(runs(1), isFalse);
      notifierOf(_tile).setPrivate(private: true);
      expect(runs(1), isTrue);
      expect(runs(2), isFalse);
    });

    testWidgets('are told from the tab menu', (tester) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            localizationsDelegates: shellLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: PrivateMenuItem(windowId: _tile)),
          ),
        ),
      );
      final checked = find.byWidgetPredicate(
        (widget) => widget is ShellIcon && widget.icon == MdiIcons.check,
      );
      expect(checked, findsNothing);
      await tester.tap(find.text('Private'));
      await tester.pumpAndSettle();
      expect(tileOf(_tile).private, isTrue);
      expect(checked, findsOneWidget);
      await tester.tap(find.text('Private'));
      await tester.pumpAndSettle();
      expect(tileOf(_tile).private, isFalse);
    });
  });

  testWidgets('a page open over it asks first, for both', (tester) async {
    notifierOf(_tile).initialize(
      const ApplicationTile(
        windowId: _tile,
        properties: WindowProperties(appId: 'app'),
        source: TileSource.client(),
      ),
    );
    final page = container
        .read(hostedTilesProvider.notifier)
        .open(const BrowserNativeState(url: 'https://a.org'), host: _tile);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: shellLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: PrivateMenuItem(windowId: _tile)),
        ),
      ),
    );
    await tester.tap(find.text('Private'));
    await tester.pumpAndSettle();
    expect(shownInView, [page]);
    expect(container.read(browserPrivacyQuestionProvider(page)), isTrue);
    expect(tileOf(_tile).private, isFalse);
    expect(tileOf(page).private, isFalse);

    container.read(browserPrivacyQuestionProvider(page).notifier).accept();
    await tester.pumpAndSettle();
    expect(tileOf(_tile).private, isTrue);
    expect(tileOf(page).private, isTrue);
  });

  testWidgets('its tab has a badge', (tester) async {
    notifierOf(_tile).initialize(
      const ApplicationTile(
        windowId: _tile,
        properties: WindowProperties(appId: 'org.veshell.files'),
        source: TileSource.native(state: FilesNativeState(path: '/')),
      ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: shellLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ApplicationTileTab(windowId: _tile, isSelected: true),
          ),
        ),
      ),
    );
    final badge = findIcon(MdiIcons.incognito);
    expect(badge, findsNothing);
    notifierOf(_tile).setPrivate(private: true);
    await tester.pump();
    await tester.pump();
    expect(badge, findsOneWidget);
    // What it reads of its application's icon.
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets("a private page's tab has its icon, which is not saved", (
    tester,
  ) async {
    // A PNG of one pixel.
    const icon =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
        'WjR9awAAAABJRU5ErkJggg==';
    notifierOf(_tile).initialize(
      const ApplicationTile(
        windowId: _tile,
        properties: WindowProperties(appId: BrowserApplication.id),
        private: true,
        source: TileSource.native(
          state: BrowserNativeState(url: 'https://a.org/', private: true),
          isOpen: true,
        ),
      ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: shellLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ApplicationTileTab(windowId: _tile, isSelected: false),
          ),
        ),
      ),
    );
    expect(find.byType(AppIconByData), findsNothing);
    events.add(
      BrowserPageChangedMessage(
        tileId: _tile.uuid,
        page: const BrowserPage(uri: 'https://a.org/', faviconData: icon),
      ),
    );
    await tester.pump();
    expect(find.byType(AppIconByData), findsOneWidget);
    expect(jsonEncode(tileOf(_tile).toJson()), isNot(contains(icon)));
    await tester.pump(const Duration(seconds: 1));
  });

  test('the launcher finds no visited page for a private tile', () {
    container
        .read(browserVisitedPagesStateProvider.notifier)
        .visit('https://visited.org/');
    Iterable<LauncherPage> pages({required bool private}) => container
        .read(launcherResultsProvider('visited', withVisitedPages: !private))
        .whereType();
    expect(pages(private: false), hasLength(1));
    expect(pages(private: true), isEmpty);
  });
}
