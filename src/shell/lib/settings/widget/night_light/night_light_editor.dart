import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/display/provider/night_light_state.dart';
import 'package:shell/settings/model/night_light_choices.dart';
import 'package:shell/settings/provider/settings_properties.dart';
import 'package:shell/settings/provider/state/night_light_setting.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';

/// The stored Night Light temperature, clamped to the supported range, or the
/// default when unset or malformed.
int nightLightTemperature(WidgetRef ref) {
  final value = ref.watch(jsonValueByPathProvider(nightLightTemperaturePath));
  if (value is! num || !value.isFinite) return nightLightTemperatureFallback;
  return value.round().clamp(
    nightLightMinTemperature,
    nightLightMaxTemperature,
  );
}

/// The Night Light entry's summary: the daily window set by hand, sunset to
/// sunrise, or that only the Helm toggle turns it on.
class NightLightValue extends ConsumerWidget {
  const NightLightValue({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final schedule = ref.watch(nightLightScheduleProvider);
    if (schedule.mode != NightLightScheduleMode.manual) {
      return Text(nightLightScheduleLabel(l10n, schedule.mode));
    }
    String label(TimeOfDay time) =>
        formatNightLightTime(l10n.localeName, time.hour, time.minute);
    return Text(l10n.timeRange(label(schedule.from), label(schedule.to)));
  }
}

/// Every Night Light setting in one panel: the schedule, its window and the
/// temperature. Each change is saved at once (the temperature when the slider
/// is released: every save rewrites the settings file, which the compositor
/// reloads).
class NightLightEditor extends ConsumerWidget {
  const NightLightEditor({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final schedule = ref.watch(nightLightScheduleProvider);
    final manual = schedule.mode == NightLightScheduleMode.manual;
    final followsTheSun =
        schedule.mode == NightLightScheduleMode.sunsetToSunrise;
    // Sunset and sunrise come from the compositor, which knows the location:
    // today's, or none when it has no location (or the Sun does not set).
    final state = ref.watch(nightLightStateProvider);
    final sunset = followsTheSun ? parseTimeOfDay(state?.from) : null;
    final sunrise = followsTheSun ? parseTimeOfDay(state?.to) : null;
    void save(String path, Object value) => ref
        .read(settingsPropertiesProvider.notifier)
        .updateProperty(path, value);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      // As tall as its content: the expanded entry sizes itself to it.
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          DropdownButtonFormField<NightLightScheduleMode>(
            key: ValueKey(schedule.mode),
            initialValue: schedule.mode,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: l10n.nightLightSchedule,
              filled: true,
            ),
            items: [
              for (final mode in NightLightScheduleMode.values)
                DropdownMenuItem(
                  value: mode,
                  child: Text(nightLightScheduleLabel(l10n, mode)),
                ),
            ],
            onChanged: (mode) {
              if (mode != null) save(nightLightSchedulePath, mode.name);
            },
          ),
          Row(
            spacing: 16,
            children: [
              Expanded(
                child: _TimeField(
                  label: l10n.nightLightFrom,
                  value: sunset ?? schedule.from,
                  enabled: manual,
                  onChanged: (time) => save(nightLightFromPath, time),
                ),
              ),
              Expanded(
                child: _TimeField(
                  label: l10n.nightLightTo,
                  value: sunrise ?? schedule.to,
                  enabled: manual,
                  onChanged: (time) => save(nightLightToPath, time),
                ),
              ),
            ],
          ),
          if (followsTheSun && (sunset == null || sunrise == null))
            Text(
              l10n.nightLightSunUnknown,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const _TemperatureSlider(),
        ],
      ),
    );
  }
}

/// A time of the schedule, picked from every half hour. A hand-edited time
/// between them is offered too, so the field shows it.
class _TimeField extends StatelessWidget {
  const _TimeField({
    required this.label,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final String label;
  final TimeOfDay value;
  final bool enabled;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = serializeTimeOfDay(value);
    final times = nightLightTimes.contains(current)
        ? nightLightTimes
        : ([...nightLightTimes, current]..sort());
    return DropdownButtonFormField<String>(
      // A form field keeps its first value: start over when the shown time
      // changes (another mode, today's sunset, a reloaded setting).
      key: ValueKey(current),
      initialValue: current,
      isExpanded: true,
      decoration: InputDecoration(labelText: label, filled: true),
      items: [
        for (final time in times)
          DropdownMenuItem(
            value: time,
            child: Text(nightLightTimeLabel(l10n, time)),
          ),
      ],
      onChanged: enabled
          ? (time) {
              if (time != null) onChanged(time);
            }
          : null,
    );
  }
}

/// The temperature, warm on the left. Saved when the drag ends; the dropped
/// value stays shown until the saved one comes back from the settings file,
/// so the handle does not jump back meanwhile.
class _TemperatureSlider extends HookConsumerWidget {
  const _TemperatureSlider();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final stored = nightLightTemperature(ref);
    final dragged = useState<double?>(null);
    final dropped = useState<(double, int)?>(null);
    final droppedValue = dropped.value;
    final value =
        dragged.value ??
        (droppedValue != null && droppedValue.$2 == stored
            ? droppedValue.$1
            : stored.toDouble());
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Row(
          children: [
            Expanded(child: Text(l10n.nightLightTemperature)),
            Text(l10n.kelvinValue(value.round())),
          ],
        ),
        Slider(
          value: value,
          min: nightLightMinTemperature.toDouble(),
          max: nightLightMaxTemperature.toDouble(),
          divisions:
              (nightLightMaxTemperature - nightLightMinTemperature) ~/ 100,
          label: l10n.kelvinValue(value.round()),
          onChanged: (value) => dragged.value = value,
          onChangeEnd: (value) {
            dragged.value = null;
            dropped.value = (value, stored);
            ref
                .read(settingsPropertiesProvider.notifier)
                .updateProperty(nightLightTemperaturePath, value.round());
          },
        ),
        Text(
          l10n.nightLightTemperatureDescription,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
