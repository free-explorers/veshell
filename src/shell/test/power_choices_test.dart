import 'package:flutter_test/flutter_test.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/settings/model/power_choices.dart';

void main() {
  test('the automatic action offers what the compositor reads', () {
    // `AutomaticPowerAction` in the compositor: no power off when idle.
    expect(automaticPowerActions, [
      'suspend',
      'hibernate',
      'suspendThenHibernate',
      'disabled',
    ]);
  });

  test('every power action has a label of its own, in every locale', () {
    final actions = {...powerButtonActions, ...automaticPowerActions};
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      final labels = actions
          .map((action) => powerActionLabel(l10n, action))
          .toSet();
      expect(labels, hasLength(actions.length), reason: '$locale');
    }
  });

  test('no locale names a raw setting value in the description', () {
    for (final locale in AppLocalizations.supportedLocales) {
      expect(
        lookupAppLocalizations(locale).automaticPowerActionDescription,
        isNot(contains('suspendThenHibernate')),
        reason: '$locale',
      );
    }
  });
}
