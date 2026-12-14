import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/application/model/launch_config.serializable.dart';
import 'package:shell/application/model/launch_handle.dart';
import 'package:shell/application/model/launch_scope_tracker.dart';
import 'package:shell/application/provider/app_launch.dart';
import 'package:shell/native_app/model/native_preview.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/shared/model/persistence_schema.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/systemd/provider/session_guard.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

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

    test('a version 2 tile shows a Wayland client', () async {
      await boot({
        'windowId': {'uuid': 'abc', 'runtimeType': 'persistent'},
        'properties': {'appId': 'foot', 'title': 'foot'},
        'displayMode': 'floating',
        'customExec': 'foot --hold',
        'resumeContext': null,
        'resumeTimedOut': false,
      }, version: 2);

      expect(
        window().source,
        const TileSource.client(
          customExec: 'foot --hold',
          displayMode: DisplayMode.floating,
        ),
      );
      expect(window().isOpen, isFalse);
    });

    test('a tile is stored with its source', () async {
      await boot({
        'windowId': {'uuid': 'abc', 'runtimeType': 'persistent'},
        'properties': {'appId': 'foot', 'title': 'foot'},
        'displayMode': 'maximized',
        'resumeContext': null,
        'resumeTimedOut': false,
        'nativeState': null,
        'isNativeOpen': false,
      }, version: 3);

      notifier().setCustomExec('foot --hold');
      // The write is asynchronous file I/O.
      for (var i = 0; i < 100; i++) {
        if ((persistedData()['source'] as Map)['customExec'] != null) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final data = persistedData();
      expect(data['source'], containsPair('kind', 'client'));
      expect(data['source'], containsPair('customExec', 'foot --hold'));
      expect(data.containsKey('customExec'), isFalse);
      expect(data['windowId'], {'uuid': 'abc', 'runtimeType': 'persistent'});
    });

    test('a native tile whose application the shell lacks shows a client of '
        'its application id', () async {
      await boot({
        'windowId': {'uuid': 'abc', 'runtimeType': 'persistent'},
        'properties': {'appId': 'veshell-gone', 'title': 'Gone'},
        'displayMode': 'maximized',
        'resumeContext': null,
        'resumeTimedOut': false,
        'nativeState': {'runtimeType': 'gone', 'path': '/'},
        'isNativeOpen': true,
      }, version: 3);

      expect(window().source, const TileSource.client());
      expect(window().properties.appId, 'veshell-gone');
      expect(window().isOpen, isFalse);
    });
  });

  group('TileSourceConverter', () {
    const converter = TileSourceConverter();

    test('keeps a client source', () {
      const source = TileSource.client(
        customExec: 'foot',
        displayMode: DisplayMode.fullscreen,
      );
      expect(converter.fromJson(converter.toJson(source)), source);
    });

    test('reads the source of an application the shell lacks as a client', () {
      expect(
        converter.fromJson({
          'kind': 'native',
          'state': {'runtimeType': 'gone'},
          'isOpen': true,
        }),
        const TileSource.client(),
      );
    });
  });

  group('NativeStateConverter', () {
    const converter = NativeStateConverter();

    test('reads the state of an application the shell lacks as none', () {
      expect(converter.fromJson({'runtimeType': 'gone', 'path': '/'}), isNull);
      expect(converter.fromJson(null), isNull);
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
