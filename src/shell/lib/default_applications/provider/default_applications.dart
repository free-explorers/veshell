import 'dart:async';
import 'dart:io';

import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/default_applications/model/mime_apps.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';
import 'package:shell/shared/util/file.dart';

part 'default_applications.g.dart';

final _log = Logger('DefaultApplications');

/// The desktop-file id of the application chosen for [role]: the shell's own
/// unless the user chose another.
@Riverpod(keepAlive: true)
String defaultApplicationId(Ref ref, DefaultApplication role) {
  final value = ref.watch(jsonValueByPathProvider(role.settingPath));
  return value is String && value.isNotEmpty ? value : role.nativeId;
}

/// The applications that can be chosen for [role]: the shell's own first,
/// then the installed ones that open what it stands for, by name.
@riverpod
Future<List<LocalizedDesktopEntry>> defaultApplicationChoices(
  Ref ref,
  DefaultApplication role,
) async {
  final entries = await ref.watch(localizedDesktopEntriesProvider.future);
  final installed = [
    for (final MapEntry(key: id, value: entry) in entries.entries)
      if (id != role.nativeId && _opens(entry, role)) entry,
  ]..sort((a, b) => _name(a).compareTo(_name(b)));
  return [?entries[role.nativeId], ...installed];
}

bool _opens(LocalizedDesktopEntry entry, DefaultApplication role) {
  final types = entry.entries[DesktopEntryKey.mimeType.string];
  return types != null &&
      types.split(';').contains(role.mimeTypes.first) &&
      entry.entries[DesktopEntryKey.hidden.string] != 'true';
}

String _name(LocalizedDesktopEntry entry) =>
    (entry.entries[DesktopEntryKey.name.string] ?? '').toLowerCase();

/// Where the choices are written for the other applications: the list they
/// read first under Veshell alone, so that another desktop of the same user
/// keeps its own.
@Riverpod(keepAlive: true)
File? mimeAppsFile(Ref ref) {
  final environment = Platform.environment;
  final config = environment['XDG_CONFIG_HOME'];
  final home = environment['HOME'];
  final directory = config != null && config.isNotEmpty
      ? config
      : (home == null ? null : p.join(home, '.config'));
  return directory == null
      ? null
      : File(p.join(directory, 'veshell-mimeapps.list'));
}

/// Tells the other applications what the user chose, as it changes: links and
/// folders open through `xdg-open`, the portals or each toolkit, which all
/// read it there.
@Riverpod(keepAlive: true)
class MimeAppsWriter extends _$MimeAppsWriter {
  Future<void> _written = Future.value();

  /// Completes once the last choice is written.
  Future<void> get written => _written;

  @override
  void build() {
    final file = ref.watch(mimeAppsFileProvider);
    final defaults = {
      for (final role in DefaultApplication.values)
        for (final mimeType in role.mimeTypes)
          mimeType: '${ref.watch(defaultApplicationIdProvider(role))}.desktop',
    };
    if (file != null) {
      _written = _written.then((_) => _write(file, defaults));
    }
  }

  Future<void> _write(File file, Map<String, String> defaults) async {
    try {
      // A file kept elsewhere (dotfiles) stays where it is.
      final target = file.existsSync()
          ? File(await file.resolveSymbolicLinks())
          : file;
      final current = target.existsSync() ? await target.readAsString() : '';
      final next = withDefaultApplications(current, defaults);
      if (next != current) {
        await target.parent.create(recursive: true);
        await writeFileAtomicallyNow(target.path, next);
      }
    } on FileSystemException catch (error) {
      _log.warning('Default applications not written: $error');
    }
  }
}
