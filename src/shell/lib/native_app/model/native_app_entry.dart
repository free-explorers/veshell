import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_state.serializable.dart';

/// The desktop entry the shell lists [app] under, so the launchers, the
/// search, the icons and the launch history treat it like any installed
/// application.
///
/// It has no `Exec`: a native application is opened by the shell, never
/// started as a process.
LocalizedDesktopEntry nativeAppDesktopEntry(
  NativeApp app,
  AppLocalizations l10n,
) {
  final (name, icon, keywords) = switch (app) {
    NativeApp.files => (
      l10n.files,
      'system-file-manager',
      l10n.filesAppKeywords,
    ),
  };
  final source = [
    '[Desktop Entry]',
    'Type=Application',
    'Name=${_singleLine(name)}',
    'Icon=$icon',
    'Keywords=${_singleLine(keywords)}',
    'Categories=System;FileManager;',
  ].join('\n');
  final desktopEntry = DesktopEntry.parse(source).copyWith(id: app.appId);
  return LocalizedDesktopEntry(
    desktopEntry: desktopEntry,
    entries: {
      for (final MapEntry(:key, :value) in desktopEntry.entries.entries)
        key: value.value,
    },
  );
}

/// A translation never spans lines, but a stray newline would end the key.
String _singleLine(String value) => value.replaceAll('\n', ' ');
