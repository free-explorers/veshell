import 'package:shell/l10n/l10n.dart';

/// The pointer acceleration profiles, in the order shown in the picker. The
/// value is the settings string and matches `AccelerationProfile` in the
/// compositor, which applies it to each libinput mouse or touchpad: `default`
/// keeps the device's own libinput default (adaptive for most devices).
const accelerationProfiles = <String>['default', 'adaptive', 'flat'];

/// The localized label for an acceleration profile string.
String accelerationProfileLabel(AppLocalizations l10n, String value) =>
    switch (value) {
      'adaptive' => l10n.accelerationProfileAdaptive,
      'flat' => l10n.accelerationProfileFlat,
      _ => l10n.accelerationProfileDefault,
    };

/// What makes a press of the touchpad a right or middle click, in the order
/// shown in the picker. The value is the settings string and matches
/// `ClickMethod` in the compositor: `default` keeps the device's own libinput
/// default, `areas` goes by the place pressed, `fingers` by the number of
/// fingers.
const touchpadClickMethods = <String>['default', 'areas', 'fingers'];

/// The localized label for a touchpad click method string.
String touchpadClickMethodLabel(AppLocalizations l10n, String value) =>
    switch (value) {
      'areas' => l10n.touchpadClickMethodAreas,
      'fingers' => l10n.touchpadClickMethodFingers,
      _ => l10n.touchpadClickMethodDefault,
    };

/// When the touchpad is used, in the order shown in the picker. The value is
/// the settings string and matches `TouchpadEnabled` in the compositor.
const touchpadEnabledChoices = <String>['always', 'withoutMouse', 'never'];

/// The localized label for when the touchpad is used.
String touchpadEnabledLabel(AppLocalizations l10n, String value) =>
    switch (value) {
      'withoutMouse' => l10n.touchpadEnabledWithoutMouse,
      'never' => l10n.touchpadEnabledNever,
      _ => l10n.touchpadEnabledAlways,
    };
