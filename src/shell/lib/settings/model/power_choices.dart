import 'package:shell/l10n/l10n.dart';

/// The power button actions, in the order shown in the picker. The value is
/// the settings string and matches `PowerButtonAction` in the compositor,
/// which handles the hardware power button. `suspendThenHibernate` is the
/// default, like `idle.automaticPowerAction`.
const powerButtonActions = <String>[
  'suspend',
  'hibernate',
  'suspendThenHibernate',
  'powerOff',
  'disabled',
];

/// The actions taken once the session has been idle for
/// `idle.automaticPowerTimeoutSeconds`, in the order shown in the picker. The
/// value is the settings string and matches `AutomaticPowerAction` in the
/// compositor, which reads an unknown value as `disabled`.
/// `suspendThenHibernate` is the default (`extra/settings/default`).
const automaticPowerActions = <String>[
  'suspend',
  'hibernate',
  'suspendThenHibernate',
  'disabled',
];

/// The localized label for a power action string, of the power button or of
/// the automatic action.
String powerActionLabel(AppLocalizations l10n, String value) => switch (value) {
  'suspend' => l10n.sleep,
  'hibernate' => l10n.hibernate,
  'powerOff' => l10n.shutDown,
  'disabled' => l10n.powerButtonDoNothing,
  _ => l10n.powerButtonSuspendThenHibernate,
};
