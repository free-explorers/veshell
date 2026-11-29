import 'dart:io';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/network_monitoring/reader/net_dev.dart';
import 'package:shell/overview/helm/monitoring_panel/network_monitoring/widget/network_monitoring.dart';
import 'package:shell/overview/helm/monitoring_panel/widget/monitoring_card.dart';
import 'package:shell/settings/provider/state/optimized_overview_setting.dart';

const _netDev = '''
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo:  900000    1000    0    0    0     0          0         0   900000    1000    0    0    0     0       0          0
wlp2s0: 5000000    4000    0    0    0     0          0         0  1000000    3000    0    0    0     0       0          0
enp0s31f6: 200000   100    0    0    0     0          0         0    50000      90    0    0    0     0       0          0
docker0:  777777    10    0    0    0     0          0         0   777777      10    0    0    0     0       0          0
''';

void main() {
  group('parseNetDev', () {
    test('sums the chosen interfaces only', () {
      expect(parseNetDev(_netDev, {'wlp2s0', 'enp0s31f6'}), (
        received: 5200000,
        sent: 1050000,
      ));
    });

    test('nothing to sum gives null', () {
      expect(parseNetDev(_netDev, {'eth9'}), isNull);
      expect(parseNetDev(_netDev, const {}), isNull);
      expect(parseNetDev('garbage', {'wlp2s0'}), isNull);
    });
  });

  test('only interfaces backed by a device count', () {
    final root = Directory.systemTemp.createTempSync('veshell-net-');
    addTearDown(() => root.deleteSync(recursive: true));
    Directory('${root.path}/wlp2s0/device').createSync(recursive: true);
    Directory('${root.path}/enp0s31f6/device').createSync(recursive: true);
    Directory('${root.path}/lo').createSync();
    Directory('${root.path}/docker0').createSync();
    expect(physicalNetworkInterfaces(root: root.path), {'wlp2s0', 'enp0s31f6'});
    expect(physicalNetworkInterfaces(root: '${root.path}/missing'), isEmpty);
  });

  group('networkRates', () {
    test('bytes per second between two readings', () {
      final rates = networkRates(
        (received: 1000, sent: 500),
        (received: 3000, sent: 1500),
        const Duration(milliseconds: 500),
      );
      expect(rates, (received: 4000.0, sent: 2000.0));
    });

    test('a counter that went down reads as no traffic', () {
      final rates = networkRates(
        (received: 5000, sent: 500),
        (received: 100, sent: 900),
        const Duration(seconds: 1),
      );
      expect(rates, (received: 0.0, sent: 400.0));
    });

    test('no time elapsed reads as no traffic', () {
      expect(
        networkRates(
          (received: 0, sent: 0),
          (received: 10, sent: 10),
          Duration.zero,
        ),
        (received: 0.0, sent: 0.0),
      );
    });
  });

  group('chart scale', () {
    test('an idle connection stays at the floor', () {
      expect(trafficChartScale([const FlSpot(0, 100)]), networkChartFloor);
    });

    test('the busiest sample is the top', () {
      final scale = trafficChartScale([
        const FlSpot(0, 1e6),
        const FlSpot(1, 4e6),
      ]);
      expect(scale, 4e6);
      expect(scaleTraffic([const FlSpot(1, 2e6)], scale), [
        const FlSpot(1, 50),
      ]);
    });
  });

  testWidgets('rates read in the unit that keeps them short', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: shellLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (built) {
            context = built;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(transferRate(context, 0), '0 kB/s');
    expect(transferRate(context, 2.5 * 1024), '2.5 kB/s');
    expect(transferRate(context, 300 * 1024), '300 kB/s');
    expect(transferRate(context, 3.2 * 1024 * 1024), '3.2 MB/s');
    expect(transferRate(context, 2 * 1024 * 1024 * 1024), '2.0 GB/s');
  });

  testWidgets('a rate badge keeps its size whatever the traffic', (
    tester,
  ) async {
    Future<Size> badgeSize(String Function(BuildContext) text) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: shellLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (context) => MonitoringBadge(
                  text: text(context),
                  widest: widestTransferRates(context),
                ),
              ),
            ),
          ),
        ),
      );
      return tester.getSize(find.byType(MonitoringBadge));
    }

    final sizes = [
      for (final rate in [0.0, 37 * 1024.0, 4.3 * 1024 * 1024, 888e9])
        await badgeSize((context) => transferRate(context, rate)),
    ];
    expect(sizes.toSet(), hasLength(1), reason: '$sizes');
  });

  testWidgets('badges are spaced apart', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [optimizedOverviewSettingProvider.overrideWithValue(true)],
        child: MaterialApp(
          home: Scaffold(
            body: MonitoringCard(
              icon: Icons.abc,
              title: 'Network',
              badges: const [
                MonitoringBadge(text: 'A', key: ValueKey('a')),
                MonitoringBadge(text: 'B', key: ValueKey('b')),
              ],
              series: const [],
            ),
          ),
        ),
      ),
    );
    final first = tester.getRect(find.byKey(const ValueKey('a')));
    final second = tester.getRect(find.byKey(const ValueKey('b')));
    expect(second.left - first.right, greaterThanOrEqualTo(8));
  });
}
