import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/display/provider/night_light_state.dart';
import 'package:shell/platform/model/event/night_light_changed/night_light_changed.serializable.dart';
import 'package:shell/settings/model/setting_group.dart';
import 'package:shell/settings/provider/settings_properties.dart';
import 'package:shell/settings/provider/state/night_light_setting.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';
import 'package:shell/settings/widget/night_light/night_light_editor.dart';

/// Records what the editor writes without touching `settings.json`.
class _FakeSettingsProperties extends SettingsProperties {
  final List<(String, dynamic)> saved = [];

  @override
  Map<String, SettingGroup> build() => const {};

  @override
  void updateProperty(String path, dynamic newValue) {
    saved.add((path, newValue));
  }
}

Future<_FakeSettingsProperties> _pump(
  WidgetTester tester, {
  Object? schedule,
  Object? from,
  Object? to,
  Object? temperature,
  NightLightChangedMessage? nightLight,
  Widget child = const NightLightEditor(),
}) async {
  final fake = _FakeSettingsProperties();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsPropertiesProvider.overrideWith(() => fake),
        jsonValueByPathProvider(
          nightLightSchedulePath,
        ).overrideWithValue(schedule),
        jsonValueByPathProvider(nightLightFromPath).overrideWithValue(from),
        jsonValueByPathProvider(nightLightToPath).overrideWithValue(to),
        jsonValueByPathProvider(
          nightLightTemperaturePath,
        ).overrideWithValue(temperature),
        nightLightStateProvider.overrideWithBuild((ref, _) => nightLight),
      ],
      child: MaterialApp(
        localizationsDelegates: shellLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  return fake;
}

/// The locale's clock format puts a narrow no-break space before AM/PM.
String _t(String text) =>
    text.replaceAll(' AM', '\u202fAM').replaceAll(' PM', '\u202fPM');

void main() {
  testWidgets('the summary names the daily window', (tester) async {
    await _pump(
      tester,
      schedule: 'manual',
      from: '21:00',
      to: '06:30',
      child: const NightLightValue(),
    );
    expect(find.text(_t('9:00 PM – 6:30 AM')), findsOneWidget);
  });

  testWidgets('without a schedule, the summary says so', (tester) async {
    await _pump(tester, schedule: 'off', child: const NightLightValue());
    expect(find.text('Off (Helm toggle only)'), findsOneWidget);
  });

  testWidgets('an unset schedule follows the Sun, the default', (tester) async {
    await _pump(tester, child: const NightLightValue());
    expect(find.text('Sunset to sunrise'), findsOneWidget);
  });

  testWidgets('one panel holds the schedule, its times and the temperature', (
    tester,
  ) async {
    await _pump(tester, schedule: 'manual', temperature: 3000);
    expect(find.text('Schedule'), findsOneWidget);
    expect(find.text('Turns On At'), findsOneWidget);
    expect(find.text('Turns Off At'), findsOneWidget);
    expect(find.text(_t('8:00 PM')), findsOneWidget);
    expect(find.text(_t('6:00 AM')), findsOneWidget);
    expect(find.text('3000 K'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
  });

  testWidgets('the panel is as tall as its content', (tester) async {
    // The expanded entry gives its editor the rest of the screen as a
    // flexible slot: the editor must not fill it.
    await _pump(
      tester,
      child: const SizedBox(
        height: 2000,
        child: Column(children: [Flexible(child: NightLightEditor())]),
      ),
    );
    expect(tester.getSize(find.byType(NightLightEditor)).height, lessThan(600));
  });

  testWidgets('picking a schedule saves it', (tester) async {
    final fake = await _pump(tester, schedule: 'off');
    await tester.tap(find.text('Off (Helm toggle only)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sunset to sunrise').last);
    await tester.pumpAndSettle();
    expect(fake.saved, [(nightLightSchedulePath, 'sunsetToSunrise')]);
  });

  testWidgets('sunset to sunrise shows the sun times and locks them', (
    tester,
  ) async {
    await _pump(
      tester,
      schedule: 'sunsetToSunrise',
      nightLight: NightLightChangedMessage(
        active: false,
        supported: true,
        from: '16:56',
        to: '08:41',
      ),
    );
    expect(find.text(_t('4:56 PM')), findsOneWidget);
    expect(find.text(_t('8:41 AM')), findsOneWidget);
    final fields = tester.widgetList<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>),
    );
    expect(fields.every((field) => field.onChanged == null), isTrue);
    expect(find.textContaining('No location'), findsNothing);
  });

  testWidgets('sunset to sunrise without a location says why', (tester) async {
    await _pump(
      tester,
      schedule: 'sunsetToSunrise',
      nightLight: NightLightChangedMessage(active: false, supported: true),
    );
    expect(find.textContaining('No location'), findsOneWidget);
  });

  testWidgets('the summary names sunset to sunrise', (tester) async {
    await _pump(
      tester,
      schedule: 'sunsetToSunrise',
      child: const NightLightValue(),
    );
    expect(find.text('Sunset to sunrise'), findsOneWidget);
  });

  testWidgets('the times only apply with a schedule', (tester) async {
    await _pump(tester, schedule: 'off');
    final fields = tester.widgetList<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>),
    );
    expect(fields, hasLength(2));
    expect(fields.every((field) => field.onChanged == null), isTrue);
  });

  testWidgets('picking a time saves it as HH:MM', (tester) async {
    final fake = await _pump(tester, schedule: 'manual');
    await tester.tap(find.text(_t('8:00 PM')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_t('9:30 PM')).last);
    await tester.pumpAndSettle();
    expect(fake.saved, [(nightLightFromPath, '21:30')]);
  });

  testWidgets('a hand-edited time is still shown', (tester) async {
    await _pump(tester, schedule: 'manual', from: '21:15');
    expect(find.text(_t('9:15 PM')), findsOneWidget);
  });
}
