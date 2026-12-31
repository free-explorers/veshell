import 'dart:io';

import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:shell/browser_app/browser_application.dart';
import 'package:shell/files_app/files_application.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/shared/mpris/model/mpris_player.dart';
import 'package:shell/terminal_app/terminal_application.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// The shell's native applications: the only place that names them.
const List<NativeApplication> nativeApplications = [
  FilesApplication(),
  TerminalApplication(),
  BrowserApplication(),
];

/// The native application with [appId], or null for any other id.
NativeApplication? nativeApplicationForAppId(String? appId) {
  for (final app in nativeApplications) {
    if (app.appId == appId) {
      return app;
    }
  }
  return null;
}

/// The native application [state] belongs to.
NativeApplication nativeApplicationOf(NativeState state) =>
    nativeApplications.firstWhere((app) => app.owns(state));

/// A native application that opens folders and has the desktop category
/// [category] (`TerminalEmulator`), or null when there is none.
NativeApplication? nativeApplicationOpeningDirectories(String category) {
  for (final app in nativeApplications) {
    if (app.categories.split(';').contains(category) &&
        app.stateForDirectory('/') != null) {
      return app;
    }
  }
  return null;
}

/// What the tile showing [state] is called (see
/// [NativeApplication.title]).
String nativeTitle(NativeState state, AppLocalizations l10n, {String? home}) =>
    nativeApplicationOf(
      state,
    ).title(state, l10n, home: home ?? Platform.environment['HOME']);

/// [state] in a tile that is [private] or not (see
/// [NativeApplication.withPrivacy]).
NativeState nativeStateWithPrivacy(
  NativeState state, {
  required bool private,
}) => nativeApplicationOf(state).withPrivacy(state, private: private);

/// The tile of a native application the media [player] plays in; null for
/// another client's player.
ApplicationTileId? nativeTileOfPlayer(WidgetRef ref, MprisPlayer player) {
  for (final app in nativeApplications) {
    if (app.tileOfPlayer(ref, player) case final tile?) {
      return tile;
    }
  }
  return null;
}

/// The picture the shell draws for a native application's icon [name], the
/// same whatever the icon theme; null for any other icon.
String? nativeAppIconAsset(String? name) {
  for (final app in nativeApplications) {
    if (app.iconName == name) {
      return app.iconAsset;
    }
  }
  return null;
}

/// The desktop entry the shell lists [app] under, so the launchers, the
/// search, the icons and the launch history treat it like any installed
/// application.
///
/// It has no `Exec`: a native application is opened by the shell, never
/// started as a process.
LocalizedDesktopEntry nativeAppDesktopEntry(
  NativeApplication app,
  AppLocalizations l10n,
) {
  final source = [
    '[Desktop Entry]',
    'Type=Application',
    'Name=${_singleLine(app.name(l10n))}',
    'Icon=${app.iconName}',
    'Keywords=${_singleLine(app.keywords(l10n))}',
    'Categories=${app.categories}',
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

/// The key a stored [NativeState] names its application's
/// [NativeApplication.stateKey] under.
const _stateKeyField = 'runtimeType';

/// Stores a tile's [NativeState] with its application's
/// [NativeApplication.stateKey], and finds that application to read it back.
/// A state of an application the shell no longer has reads as none.
class NativeStateConverter implements JsonConverter<NativeState?, Object?> {
  const NativeStateConverter();

  @override
  NativeState? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final data = json.cast<String, dynamic>();
    final key = data[_stateKeyField];
    for (final app in nativeApplications) {
      if (app.stateKey == key) {
        return app.stateFromJson(data);
      }
    }
    return null;
  }

  @override
  Object? toJson(NativeState? state) => state == null
      ? null
      : {
          ...state.toJson(),
          _stateKeyField: nativeApplicationOf(state).stateKey,
        };
}
