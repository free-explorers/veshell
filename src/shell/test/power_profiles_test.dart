import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/model/power_profiles_state.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/power_profiles.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/widget/battery_card.dart';
import 'package:shell/settings/widget/power/power_profile_editor.dart';

import 'devices_fakes.dart';

const _all = ['power-saver', 'balanced', 'performance'];

class _Service implements PowerProfilesService {
  _Service(this.state, {this.refuses = false});

  PowerProfilesState? state;
  final bool refuses;
  final _changes = StreamController<void>.broadcast();

  void change(PowerProfilesState next) {
    state = next;
    _changes.add(null);
  }

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<PowerProfilesState?> read() async => state;

  @override
  Future<void> activate(String profile) async {
    if (refuses) throw StateError('refused');
    state = PowerProfilesState(active: profile, available: state!.available);
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Service service,
  Widget child, {
  Locale locale = const Locale('en'),
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [powerProfilesServiceProvider.overrideWithValue(service)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: shellLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SizedBox(width: 380, child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Widget _card() => BatteryCard(FakeBattery('', percentage: 72));

void main() {
  test('reads the daemon properties, the missing ones as empty', () {
    DBusValue dicts(List<Map<String, String>> list) => DBusArray(
      DBusSignature('a{sv}'),
      [
        for (final map in list)
          DBusDict.stringVariant({
            for (final entry in map.entries) entry.key: DBusString(entry.value),
          }),
      ],
    );
    final state = PowerProfilesState.fromProperties({
      'ActiveProfile': const DBusString('performance'),
      'Profiles': dicts([
        {'Profile': 'balanced', 'Driver': 'x'},
        {'Profile': 'performance'},
      ]),
      'PerformanceDegraded': const DBusString('lap-detected'),
      'ActiveProfileHolds': dicts([
        {'Profile': 'power-saver', 'ApplicationId': 'other'},
        {'Profile': 'performance', 'ApplicationId': 'game'},
      ]),
    });
    expect(state.active, 'performance');
    expect(state.available, ['balanced', 'performance']);
    expect(state.degradation, 'lap-detected');
    expect(state.holders, ['game']);
    final empty = PowerProfilesState.fromProperties(const {});
    expect((empty.active, empty.available.length), ('', 0));
  });

  testWidgets('the battery card activates a profile', (tester) async {
    final service = _Service(
      const PowerProfilesState(active: 'balanced', available: _all),
    );
    await _pump(tester, service, _card());
    expect(find.text('Balanced'), findsOneWidget);
    await tester.tap(find.byTooltip('Power saver'));
    await tester.pumpAndSettle();
    expect(service.state!.active, 'power-saver');
    expect(find.text('Power saver'), findsOneWidget);
    // The active one again: nothing to do.
    await tester.tap(find.byTooltip('Power saver'));
    await tester.pumpAndSettle();
    expect(service.state!.active, 'power-saver');
  });

  testWidgets('it follows a change made elsewhere, and says why', (
    tester,
  ) async {
    final service = _Service(
      const PowerProfilesState(active: 'balanced', available: _all),
    );
    await _pump(tester, service, _card());
    service.change(
      const PowerProfilesState(
        active: 'performance',
        available: _all,
        holders: ['game'],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Performance'), findsOneWidget);
    expect(find.text('Asked for by game'), findsOneWidget);
    service.change(
      const PowerProfilesState(
        active: 'performance',
        available: _all,
        degradation: 'high-operating-temperature',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Reduced: too hot'), findsOneWidget);
  });

  testWidgets('a refused change keeps the active profile', (tester) async {
    final service = _Service(
      const PowerProfilesState(active: 'balanced', available: _all),
      refuses: true,
    );
    await _pump(tester, service, _card());
    await tester.tap(find.byTooltip('Performance'));
    await tester.pumpAndSettle();
    expect(find.text('Balanced'), findsOneWidget);
    expect(find.text('The request failed'), findsOneWidget);
  });

  testWidgets('without a choice, the card has no selector', (tester) async {
    await _pump(tester, _Service(null), _card());
    expect(find.byType(SegmentedButton<String>), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _pump(
      tester,
      _Service(
        const PowerProfilesState(active: 'balanced', available: ['balanced']),
      ),
      _card(),
    );
    expect(find.byType(SegmentedButton<String>), findsNothing);
  });

  testWidgets('the card fits its long names', (tester) async {
    for (final locale in AppLocalizations.supportedLocales) {
      await _pump(
        tester,
        _Service(
          const PowerProfilesState(
            active: 'power-saver',
            available: _all,
            holders: ['org.example.ALongApplicationIdentifier'],
          ),
        ),
        _card(),
        locale: locale,
      );
      expect(tester.takeException(), isNull, reason: '$locale');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the setting names and activates a profile', (tester) async {
    final service = _Service(
      const PowerProfilesState(active: 'balanced', available: _all),
    );
    await _pump(
      tester,
      service,
      const Column(
        children: [
          PowerProfileValue(),
          Flexible(child: PowerProfileEditor()),
        ],
      ),
    );
    expect(find.text('Balanced'), findsNWidgets(2));
    await tester.tap(find.text('Performance'));
    await tester.pumpAndSettle();
    expect(service.state!.active, 'performance');
    expect(find.text('Performance'), findsNWidgets(2));
  });

  testWidgets('the setting says that there is no daemon', (tester) async {
    await _pump(
      tester,
      _Service(null),
      const Column(children: [PowerProfileValue(), PowerProfileEditor()]),
    );
    expect(find.text('Unavailable'), findsOneWidget);
    expect(find.textContaining('power-profiles-daemon'), findsOneWidget);
  });
}
