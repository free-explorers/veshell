import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart' show IconData;
import 'package:shell/l10n/l10n.dart';

/// The machine's power profiles, by the names the daemon gives them.
@immutable
class PowerProfilesState {
  const PowerProfilesState({
    required this.active,
    required this.available,
    this.degradation = '',
    this.holders = const [],
  });

  /// Reads the daemon's properties. One that is missing or malformed reads
  /// as empty.
  factory PowerProfilesState.fromProperties(Map<String, DBusValue> properties) {
    String text(DBusValue? value) => value is DBusString ? value.value : '';
    List<Map<String, DBusValue>> dicts(DBusValue? value) =>
        value != null && value.signature == DBusSignature('aa{sv}')
        ? [for (final dict in value.asArray()) dict.asStringVariantDict()]
        : const [];
    final active = text(properties['ActiveProfile']);
    return PowerProfilesState(
      active: active,
      available: [
        for (final profile in dicts(properties['Profiles']))
          text(profile['Profile']),
      ],
      degradation: text(properties['PerformanceDegraded']),
      holders: [
        for (final hold in dicts(properties['ActiveProfileHolds']))
          if (text(hold['Profile']) == active) text(hold['ApplicationId']),
      ],
    );
  }

  final String active;

  /// The profiles the machine has, from the least to the most power.
  final List<String> available;

  /// Why the performance profile is held back; empty when it is not.
  final String degradation;

  /// The applications that asked for the active profile, for as long as they
  /// need it.
  final List<String> holders;
}

/// The localized name of a power profile.
String powerProfileLabel(AppLocalizations l10n, String profile) =>
    switch (profile) {
      'power-saver' => l10n.powerProfileSaver,
      'balanced' => l10n.powerProfileBalanced,
      'performance' => l10n.powerProfilePerformance,
      _ => profile,
    };

/// The icon of a power profile.
IconData powerProfileIcon(String profile) => switch (profile) {
  'power-saver' => MdiIcons.speedometerSlow,
  'performance' => MdiIcons.speedometer,
  _ => MdiIcons.speedometerMedium,
};

/// What there is to know of the active profile, if anything: why it does not
/// perform, or which application asked for it.
String? powerProfileNote(AppLocalizations l10n, PowerProfilesState state) {
  if (state.active == 'performance' && state.degradation.isNotEmpty) {
    return switch (state.degradation) {
      'lap-detected' => l10n.powerProfileOnLap,
      'high-operating-temperature' => l10n.powerProfileTooHot,
      _ => l10n.powerProfileReduced,
    };
  }
  final holder = state.holders.where((name) => name.isNotEmpty).firstOrNull;
  return holder == null ? null : l10n.powerProfileHeldBy(holder);
}
