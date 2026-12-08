import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart'
    hide Locale;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:shell/application/model/launch_config.serializable.dart';
import 'package:shell/application/model/launch_handle.dart';
import 'package:shell/application/model/launch_scope_tracker.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_app_entry.dart';
import 'package:shell/native_app/model/native_preview.dart';
import 'package:shell/native_app/model/native_state.serializable.dart';
import 'package:shell/native_app/model/native_state_summary.dart';
import 'package:shell/shared/model/persistence_schema.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/util/file.dart';
import 'package:shell/systemd/provider/session_guard.dart';
import 'package:shell/window/model/persistent_window.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/persistent_window_state.dart';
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
    const windowId = PersistentWindowId('abc');
    late Directory directory;
    late ProviderContainer container;
    late ProviderSubscription<PersistentWindow> subscription;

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
        persistentWindowStateProvider(windowId),
        (_, _) {},
      );
    }

    PersistentWindow window() =>
        container.read(persistentWindowStateProvider(windowId));
    PersistentWindowState notifier() =>
        container.read(persistentWindowStateProvider(windowId).notifier);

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

    test('a version 2 tile shows a Wayland client', () async {
      await boot({
        'windowId': {'uuid': 'abc', 'runtimeType': 'persistent'},
        'properties': {'appId': 'foot', 'title': 'foot'},
        'displayMode': 'maximized',
        'resumeContext': null,
        'resumeTimedOut': false,
      }, version: 2);

      expect(window().isNative, isFalse);
      expect(window().isNativeOpen, isFalse);
      expect(window().isOpen, isFalse);
    });

    test('a native tile is always maximized', () async {
      await boot({
        'windowId': {'uuid': 'abc', 'runtimeType': 'persistent'},
        'properties': {'appId': NativeApp.files.appId, 'title': '~'},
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
          'properties': {'appId': NativeApp.files.appId, 'title': '~/src'},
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
        expect(window().isNative, isTrue);
        expect(window().isNativeOpen, isFalse);
        expect(
          window().nativeState,
          const NativeState.files(
            path: '/home/user/src',
            selectedPath: '/home/user/src/veshell',
            scrollOffset: 120,
          ),
        );
      });

      test('reopens on click without starting a process', () async {
        final process = await notifier().launchSelf();

        expect(process, isNull);
        expect(window().isNativeOpen, isTrue);
        expect(window().isOpen, isTrue);
        expect(window().isWaitingForSurface, isFalse);
      });

      test('keeps its state when it closes to its placeholder', () async {
        await notifier().launchSelf();
        notifier().updateNativeState(
          const NativeState.files(path: '/home/user/Documents'),
        );
        final requestSubscription = container.listen(
          windowCloseRequestsProvider(windowId),
          (_, _) {},
        );
        addTearDown(requestSubscription.close);
        final requests = requestSubscription.read();

        notifier().closeWindow();
        await flushPendingWrites();

        expect(window().isNativeOpen, isFalse);
        expect(
          window().nativeState,
          const NativeState.files(path: '/home/user/Documents'),
        );
        // The tile captures its last frame on the request.
        expect(requestSubscription.read(), requests + 1);
        expect(
          (persistedData()['nativeState'] as Map)['path'],
          '/home/user/Documents',
        );
      });

      test('names its tab after its state', () {
        final home = Platform.environment['HOME'];
        notifier().updateNativeState(NativeState.files(path: '$home/Music'));

        expect(window().properties.title, '~/Music');
      });
    });
  });

  group('nativeStateSummary', () {
    test('spells the home directory ~', () {
      String summary(String path) => nativeStateSummary(
        NativeState.files(path: path),
        homeDirectory: '/home/user',
      );

      expect(summary('/home/user'), '~');
      expect(summary('/home/user/Documents'), '~/Documents');
      expect(summary('/home/username'), '/home/username');
      expect(summary('/etc'), '/etc');
    });

    test("names the trash's files by the trash", () {
      String summary(String path) => nativeStateSummary(
        NativeState.files(path: path),
        homeDirectory: '/home/user',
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
        NativeApp.files,
        lookupAppLocalizations(const Locale('fr')),
      );

      expect(entry.desktopEntry.id, 'veshell.files');
      expect(entry.entries[DesktopEntryKey.name.string], 'Fichiers');
      expect(entry.entries[DesktopEntryKey.exec.string], isNull);
      // The icon is the shell's own folder, whatever the icon theme.
      expect(
        nativeAppGlyph(entry.entries[DesktopEntryKey.icon.string]),
        MdiIcons.folder,
      );
      expect(nativeAppGlyph('system-file-manager'), isNull);
      expect(NativeApp.forAppId(entry.desktopEntry.id!), NativeApp.files);
      expect(NativeApp.forAppId('org.gnome.Nautilus'), isNull);
    });
  });

  group('bakeNativePreview', () {
    Uint8List frame(int width, int height, int Function(int x, int y) shade) {
      final pixels = Uint8List(width * height * 4);
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final index = (y * width + x) * 4;
          final value = shade(x, y);
          pixels
            ..[index] = value
            ..[index + 1] = value
            ..[index + 2] = value
            ..[index + 3] = 255;
        }
      }
      return pixels;
    }

    test('keeps one pixel per frost sigma', () {
      // A 1000 × 500 frame is frosted with sigma 10 (2% of its short side).
      final baked = bakeNativePreview(
        1000,
        500,
        frame(1000, 500, (x, y) => x < 500 ? 0 : 255),
      );

      expect(baked, isNotNull);
      expect((baked!.width, baked.height), (100, 50));
      expect(baked.pixels.length, 100 * 50 * 4);
      // The left half stays dark and the right half light: only detail is
      // lost.
      expect(baked.pixels[(25 * 100 + 10) * 4], lessThan(20));
      expect(baked.pixels[(25 * 100 + 90) * 4], greaterThan(235));
    });

    test('stores nothing for a plain frame', () {
      expect(
        bakeNativePreview(400, 300, frame(400, 300, (x, y) => 40)),
        isNull,
      );
      expect(bakeNativePreview(400, 300, Uint8List(400 * 300 * 4)), isNull);
    });
  });
}
