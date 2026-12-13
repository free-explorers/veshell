import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart'
    hide Locale;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/application/model/launch_config.serializable.dart';
import 'package:shell/application/model/launch_handle.dart';
import 'package:shell/application/model/launch_scope_tracker.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/files_app/files_application.dart';
import 'package:shell/files_app/model/files_state.serializable.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/shared/model/persistence_schema.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/util/file.dart';
import 'package:shell/systemd/provider/session_guard.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/window_close_requests.dart';

/// Fails any launch: a native tile must never start a process.
class _NoLaunch extends AppLaunch {
  @override
  Future<LaunchHandle> launch(
    LaunchConfig config, {
    required WindowId forWindowId,
    ScopeIdentity? scope,
    Set<String>? carriedOutBy,
  }) => throw StateError('a native tile started a process');

  @override
  void cancelPendingLaunch(WindowId windowId) {}
}

void main() {
  group('persisted tile', () {
    const windowId = ApplicationTileId('abc');
    late Directory directory;
    late ProviderContainer container;
    late ProviderSubscription<ApplicationTile> subscription;

    Future<void> boot(Map<String, dynamic> data, {required int version}) async {
      File('${directory.path}/persistent_window_abc.json').writeAsStringSync(
        jsonEncode({
          persistenceEnvelopeKey: {
            'store': PersistenceStore.persistentWindow.name,
            'version': version,
          },
          'data': data,
        }),
      );
      container = ProviderContainer(
        overrides: [
          appLaunchProvider.overrideWith(_NoLaunch.new),
          persistenceDirectoryProvider.overrideWithValue(directory),
          prepareForShutdownSignalsProvider.overrideWith(
            (ref) => const Stream<bool>.empty(),
          ),
        ],
      );
      await container.read(persistentStorageStateProvider.future);
      container.listen(sessionGuardProvider, (_, _) {});
      subscription = container.listen(
        applicationTileStateProvider(windowId),
        (_, _) {},
      );
    }

    ApplicationTile window() =>
        container.read(applicationTileStateProvider(windowId));
    ApplicationTileState notifier() =>
        container.read(applicationTileStateProvider(windowId).notifier);

    Map<String, dynamic> persistedData() {
      final raw =
          jsonDecode(
                File(
                  '${directory.path}/persistent_window_abc.json',
                ).readAsStringSync(),
              )
              as Map;
      return (raw['data'] as Map).cast<String, dynamic>();
    }

    setUp(() {
      directory = Directory.systemTemp.createTempSync('veshell_native_tile_');
    });

    tearDown(() {
      subscription.close();
      container.dispose();
      directory.deleteSync(recursive: true);
    });

    test('a native tile is always maximized', () async {
      await boot({
        'windowId': {'uuid': 'abc', 'runtimeType': 'persistent'},
        'properties': {'appId': FilesApplication.id, 'title': '~'},
        // Saved floating by an earlier build.
        'displayMode': 'floating',
        'nativeState': {'runtimeType': 'files', 'path': '/home/user'},
        'isNativeOpen': false,
      }, version: 3);

      expect(window().displayMode, DisplayMode.maximized);
      notifier().setDisplayMode(DisplayMode.floating);
      expect(window().displayMode, DisplayMode.maximized);
    });

    group('a Files tile', () {
      setUp(() async {
        await boot({
          'windowId': {'uuid': 'abc', 'runtimeType': 'persistent'},
          'properties': {'appId': FilesApplication.id, 'title': '~/src'},
          'displayMode': 'maximized',
          'nativeState': {
            'runtimeType': 'files',
            'path': '/home/user/src',
            'selectedPath': '/home/user/src/veshell',
            'scrollOffset': 120.0,
          },
          // Left open by the previous session.
          'isNativeOpen': true,
        }, version: 3);
      });

      test('restores closed, with its exact state', () {
        expect(window().source, isA<NativeSource>());
        expect(window().native!.isOpen, isFalse);
        expect(
          window().native?.state,
          const FilesNativeState(
            path: '/home/user/src',
            selectedPath: '/home/user/src/veshell',
            scrollOffset: 120,
          ),
        );
      });

      test('reopens on click without starting a process', () async {
        final process = await notifier().launchSelf();

        expect(process, isNull);
        expect(window().native!.isOpen, isTrue);
        expect(window().isOpen, isTrue);
        expect(window().client, isNull);
      });

      test('keeps its state when it closes to its placeholder', () async {
        await notifier().launchSelf();
        notifier().updateNativeState(
          const FilesNativeState(path: '/home/user/Documents'),
        );
        final requestSubscription = container.listen(
          windowCloseRequestsProvider(windowId),
          (_, _) {},
        );
        addTearDown(requestSubscription.close);
        final requests = requestSubscription.read();

        notifier().closeWindow();
        await flushPendingWrites();

        expect(window().native!.isOpen, isFalse);
        expect(
          window().native?.state,
          const FilesNativeState(path: '/home/user/Documents'),
        );
        // The tile captures its last frame on the request.
        expect(requestSubscription.read(), requests + 1);
        expect(
          ((persistedData()['source'] as Map)['state'] as Map)['path'],
          '/home/user/Documents',
        );
        // Under its application's key, which reads it back.
        expect(
          ((persistedData()['source'] as Map)['state'] as Map)['runtimeType'],
          'files',
        );
      });

      test('names its tab after its state', () {
        final home = Platform.environment['HOME'];
        notifier().updateNativeState(FilesNativeState(path: '$home/Music'));

        expect(window().properties.title, '~/Music');
      });
    });
  });

  group('filesTitle', () {
    test('spells the home directory ~', () {
      String summary(String path) => filesTitle(path, home: '/home/user');

      expect(summary('/home/user'), '~');
      expect(summary('/home/user/Documents'), '~/Documents');
      expect(summary('/home/username'), '/home/username');
      expect(summary('/etc'), '/etc');
    });

    test("names the trash's files by the trash", () {
      String summary(String path) => filesTitle(
        path,
        home: '/home/user',
        trash: (path: '/home/user/.local/share/Trash/files', label: 'Trash'),
      );

      expect(summary('/home/user/.local/share/Trash/files'), 'Trash');
      expect(summary('/home/user/.local/share/Trash/files/a'), 'Trash/a');
      expect(summary('/home/user/.local/share/Trash'), '~/.local/share/Trash');
    });
  });

  group('nativeAppDesktopEntry', () {
    test('lists Files under its reserved id, with nothing to execute', () {
      final entry = nativeAppDesktopEntry(
        const FilesApplication(),
        lookupAppLocalizations(const Locale('fr')),
      );

      expect(entry.desktopEntry.id, 'veshell.files');
      expect(entry.entries[DesktopEntryKey.name.string], 'Fichiers');
      expect(entry.entries[DesktopEntryKey.exec.string], isNull);
      // The icon is the shell's own folder, whatever the icon theme.
      expect(
        nativeAppIconAsset(entry.entries[DesktopEntryKey.icon.string]),
        'assets/native-app-files.svg',
      );
      expect(nativeAppIconAsset('system-file-manager'), isNull);
      expect(
        nativeApplicationForAppId(entry.desktopEntry.id),
        isA<FilesApplication>(),
      );
      expect(nativeApplicationForAppId('org.gnome.Nautilus'), isNull);
    });
  });
}
