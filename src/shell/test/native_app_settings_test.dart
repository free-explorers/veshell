import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/native_applications.dart';

void main() {
  test('a native application keeps its settings under its state key', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final groups = {
      for (final app in nativeApplications) app.stateKey: ?app.settings(l10n),
    };

    // Only Web has settings of its own; the files listing's are the shell's.
    expect(groups.keys, ['browser']);
    expect(
      groups['browser']!.children.keys.map((key) => 'browser.$key'),
      containsAll([
        browserSearchEnginePath,
        browserBlockAdsPath,
        browserAskDownloadLocationPath,
        browserCookiesPath,
      ]),
    );
  });
}
