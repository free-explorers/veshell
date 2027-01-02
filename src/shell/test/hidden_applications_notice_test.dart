import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/model/monitor_configuration.serializable.dart';
import 'package:shell/monitor/model/screen_configuration.serializable.dart';
import 'package:shell/monitor/provider/active_monitor_ids.dart';
import 'package:shell/monitor/provider/monitor_configuration_state.dart';
import 'package:shell/notification/model/notification.serializable.dart';
import 'package:shell/notification/provider/notification_channel.dart';
import 'package:shell/notification/provider/system_notification_manager.dart';
import 'package:shell/platform/model/event/platform_event.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/screen/model/screen.serializable.dart';
import 'package:shell/screen/model/screen_manager_state.serializable.dart';
import 'package:shell/screen/provider/hidden_applications_notice.dart';
import 'package:shell/screen/provider/open_application_count.dart';
import 'package:shell/screen/provider/pointer_screen.dart';
import 'package:shell/screen/provider/screen_manager.dart';

class _Layout extends MonitorConfigurationState {
  _Layout(this.screenId);
  final ScreenId screenId;

  @override
  MonitorConfiguration build(MonitorId monitorId) => MonitorConfiguration(
    displayMode: ScreenDisplayMode.splitHorizontal,
    screenList: [ScreenConfiguration(flex: 100, screenId: screenId)].lock,
  );
}

class _Screens extends ScreenManager {
  @override
  ScreenManagerState build() =>
      ScreenManagerState(screenIds: {'laptop', 'external', 'spare'}.lock);
}

class _Connected extends Notifier<ISet<MonitorId>> {
  @override
  ISet<MonitorId> build() => {'eDP-1', 'DP-2'}.lock;

  void set(Set<MonitorId> ids) => state = ids.lock;
}

class _Count extends Notifier<int> {
  @override
  int build() => 2;

  void set(int count) => state = count;
}

final _connected = NotifierProvider<_Connected, ISet<MonitorId>>(
  _Connected.new,
);

/// The applications running on the external monitor's screen.
final _external = NotifierProvider<_Count, int>(_Count.new);

void main() {
  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        platformManagerProvider.overrideWithValue(
          const Stream<PlatformEvent>.empty(),
        ),
        activeMonitorIdsProvider.overrideWith((ref) => ref.watch(_connected)),
        screenManagerProvider.overrideWith(_Screens.new),
        monitorConfigurationStateProvider(
          'eDP-1',
        ).overrideWith(() => _Layout('laptop')),
        monitorConfigurationStateProvider(
          'DP-2',
        ).overrideWith(() => _Layout('external')),
        openApplicationCountForScreenProvider.overrideWith(
          (ref, screenId) => screenId == 'external' ? ref.watch(_external) : 0,
        ),
      ],
    );
    addTearDown(container.dispose);
    container
      ..listen(hiddenApplicationsNoticeProvider, (_, _) {})
      // The pointer is on the monitor about to be unplugged.
      ..read(pointerScreenProvider.notifier).set('external');
  });

  Future<void> connect(Set<MonitorId> ids) async {
    container.read(_connected.notifier).set(ids);
    await pumpEventQueue();
  }

  final channel = screenMenuNotificationChannel('laptop');
  Iterable<Notification> notices() =>
      container.read(notificationChannelProvider(channel));
  SystemNotificationManager manager() =>
      container.read(systemNotificationManagerProvider.notifier);

  test(
    'unplugging a monitor announces its applications on the one left',
    () async {
      await pumpEventQueue();
      expect(notices(), isEmpty);

      await connect({'eDP-1'});
      expect(notices().single.dbusNotification.summary, '2 open applications');

      // The count follows, and the notice leaves with the last application.
      container.read(_external.notifier).set(1);
      await pumpEventQueue();
      expect(notices().single.dbusNotification.summary, '1 open application');
      container.read(_external.notifier).set(0);
      await pumpEventQueue();
      expect(notices(), isEmpty);
    },
  );

  test('a monitor without applications is not announced', () async {
    container.read(_external.notifier).set(0);
    await connect({'eDP-1'});
    expect(notices(), isEmpty);

    // Nor is an application that opens on a screen already hidden.
    container.read(_external.notifier).set(1);
    await pumpEventQueue();
    expect(notices(), isEmpty);
  });

  test('the notice leaves when the monitor is back', () async {
    await connect({'eDP-1'});
    await connect({'eDP-1', 'DP-2'});
    expect(notices(), isEmpty);
  });

  test('a screen the user hides is not announced', () async {
    await pumpEventQueue();
    final laptop = container.read(
      monitorConfigurationStateProvider('eDP-1').notifier,
    );
    // Replaced by another screen.
    container
        .read(monitorConfigurationStateProvider('DP-2').notifier)
        .showScreenInPlaceOf('external', 'spare');
    await pumpEventQueue();
    expect(
      container.read(hiddenScreenApplicationCountsProvider)['external'],
      2,
    );
    expect(notices(), isEmpty);

    // Ticked, then unticked.
    laptop.mergeScreen('external', targetScreenId: 'laptop');
    await pumpEventQueue();
    laptop.unmergeScreen('external');
    await pumpEventQueue();
    expect(notices(), isEmpty);
  });

  test('unticking a screen of an unplugged monitor is not announced', () async {
    await connect({'eDP-1'});
    manager().act(notices().single.id, 'show');
    await pumpEventQueue();
    container
        .read(monitorConfigurationStateProvider('eDP-1').notifier)
        .unmergeScreen('external');
    await pumpEventQueue();
    expect(notices(), isEmpty);
  });

  test('dismissed, it only comes back for another unplugged monitor', () async {
    await connect({'eDP-1'});
    manager().dismiss(notices().single.id, channel);
    container.read(_external.notifier).set(3);
    await pumpEventQueue();
    expect(notices(), isEmpty);

    await connect({'eDP-1', 'DP-2'});
    await connect({'eDP-1'});
    expect(notices(), hasLength(1));
  });

  test('it waits for a monitor when none is left', () async {
    await connect({});
    expect(notices(), isEmpty);
    await connect({'eDP-1'});
    expect(notices(), hasLength(1));
  });

  test('"Show here" merges the hidden screens', () async {
    await connect({'eDP-1'});
    manager().act(notices().single.id, 'show');
    await pumpEventQueue();

    expect(notices(), isEmpty);
    expect(
      container
          .read(monitorConfigurationStateProvider('eDP-1'))
          .screenList
          .single
          .shownScreenIds,
      ['laptop', 'external'],
    );
  });
}
