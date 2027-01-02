import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/provider/active_monitor_ids.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/monitor/provider/effective_mirror_source.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/monitor/provider/monitor_manager.dart';
import 'package:shell/platform/model/event/monitor_layout_changed/monitor_layout_changed.serializable.dart';
import 'package:shell/platform/model/event/platform_event.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/screen/provider/monitor_for_screen.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/screen/provider/screen_slot.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/util/file.dart';

const _mode = Mode(size: Size(1920, 1080), refreshRate: 60000);

Monitor _monitor(String name, {required int viewId}) => Monitor(
  name: name,
  description: '$name panel',
  physicalProperties: const PhysicalProperties(
    size: Size(600, 340),
    make: 'Acme',
    model: 'Panel',
  ),
  scale: 1,
  location: Offset.zero,
  currentMode: _mode,
  preferredMode: _mode,
  modes: const [_mode],
  viewId: viewId,
);

void main() {
  late Directory directory;
  late StreamController<PlatformEvent> controller;
  late ProviderContainer container;
  var revision = 0;

  Future<ProviderContainer> start() async {
    final container = ProviderContainer(
      overrides: [
        persistenceDirectoryProvider.overrideWithValue(directory),
        platformManagerProvider.overrideWithValue(controller.stream),
        // Regular displays: the mirror setting lives in the user's
        // configuration directory, which tests must not read.
        for (final monitorId in ['eDP-1', 'HDMI-1'])
          effectiveMirrorSourceProvider(monitorId).overrideWithValue(null),
      ],
    );
    await container.read(persistentStorageStateProvider.future);
    container
      ..listen(connectedMonitorListProvider, (_, _) {})
      ..listen(monitorManagerProvider, (_, _) {})
      ..listen(activeMonitorIdsProvider, (_, _) {});
    return container;
  }

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('veshell_monitor_manager_');
    controller = StreamController<PlatformEvent>.broadcast();
    container = await start();
  });

  tearDown(() async {
    container.dispose();
    await controller.close();
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });

  Future<void> connect(List<String> names) async {
    revision++;
    controller.add(
      PlatformEvent.monitorLayoutChanged(
        method: 'monitor_layout_changed',
        message: MonitorLayoutChangedMessage(
          revision: revision,
          monitors: [
            for (final (index, name) in names.indexed)
              _monitor(name, viewId: index + 1),
          ],
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
  }

  List<String> screensOf(String monitorId) => [
    for (final configuration
        in container
            .read(monitorConfigurationStateProvider(monitorId))
            .screenList)
      configuration.screenId,
  ];

  test('a connected monitor gets a screen', () async {
    await connect(['eDP-1', 'HDMI-1']);

    final screens = screensOf('HDMI-1');
    expect(screens, hasLength(1));
    expect(
      container.read(screenManagerProvider).screenIds,
      contains(screens.single),
    );
  });

  test('a monitor gets a fresh screen when its screen was deleted while it '
      'was unplugged', () async {
    await connect(['eDP-1', 'HDMI-1']);
    final deletedScreenId = screensOf('HDMI-1').single;

    await connect(['eDP-1']);
    container
        .read(screenManagerProvider.notifier)
        .removeScreen(deletedScreenId);
    await connect(['eDP-1', 'HDMI-1']);

    final screens = screensOf('HDMI-1');
    expect(screens, hasLength(1));
    expect(screens.single, isNot(deletedScreenId));
    expect(
      container.read(screenManagerProvider).screenIds,
      contains(screens.single),
    );
  });

  test('a monitor keeps its screen across an unplug', () async {
    await connect(['eDP-1', 'HDMI-1']);
    final screenId = screensOf('HDMI-1').single;

    await connect(['eDP-1']);
    await connect(['eDP-1', 'HDMI-1']);

    expect(screensOf('HDMI-1'), [screenId]);
  });

  MonitorConfigurationState layoutOf(String monitorId) =>
      container.read(monitorConfigurationStateProvider(monitorId).notifier);

  test(
    'a screen merged while its monitor was unplugged returns to it',
    () async {
      await connect(['eDP-1', 'HDMI-1']);
      final laptop = screensOf('eDP-1').single;
      final external = screensOf('HDMI-1').single;

      await connect(['eDP-1']);
      layoutOf('eDP-1').mergeScreen(external, targetScreenId: laptop);
      expect(container.read(monitorForScreenProvider(external)), 'eDP-1');
      expect(
        container.read(unpluggedMonitorForScreenProvider(external)),
        'HDMI-1',
      );

      await connect(['eDP-1', 'HDMI-1']);
      expect(screensOf('HDMI-1'), [external]);
      expect(layoutOf('eDP-1').state.screenList.single.shownScreenIds, [
        laptop,
      ]);
    },
  );

  test(
    'a monitor that only showed a borrowed screen gets its own back',
    () async {
      await connect(['eDP-1', 'HDMI-1']);
      final laptop = screensOf('eDP-1').single;
      final external = screensOf('HDMI-1').single;

      await connect(['eDP-1']);
      layoutOf('eDP-1').showScreenInPlaceOf(laptop, external);
      await connect(['eDP-1', 'HDMI-1']);

      expect(screensOf('HDMI-1'), [external]);
      expect(screensOf('eDP-1'), [laptop]);
    },
  );

  test(
    'a borrowed screen returns after a restart with both monitors',
    () async {
      await connect(['eDP-1', 'HDMI-1']);
      final laptop = screensOf('eDP-1').single;
      final external = screensOf('HDMI-1').single;
      await connect(['eDP-1']);
      layoutOf('eDP-1').mergeScreen(external, targetScreenId: laptop);
      await flushPendingWrites();

      container.dispose();
      container = await start();
      await connect(['eDP-1', 'HDMI-1']);

      expect(screensOf('HDMI-1'), [external]);
      expect(layoutOf('eDP-1').state.screenList.single.shownScreenIds, [
        laptop,
      ]);
    },
  );
}
