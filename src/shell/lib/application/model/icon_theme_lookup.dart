import 'dart:io';

import 'package:collection/collection.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';

/// When each of the existing [directories] last changed, by path.
Map<String, DateTime> directoryChangeTimes(Iterable<String> directories) => {
  for (final path in directories)
    if (FileStat.statSync(path) case final stat
        when stat.type == FileSystemEntityType.directory)
      path: stat.changed,
};

/// Finds icons in a [FreedesktopIconTheme], indexed again once the icon
/// directories have changed: one time, however many lookups wait for it.
///
/// [FreedesktopIconTheme.findIcon] refreshes itself too, but for each lookup
/// on its own, and without recording that it did. The launcher looks up every
/// application at once, so after a change to an icon directory its first
/// opening indexed the whole theme a hundred times over, on every core, and
/// froze the system. Here the change is noticed first, and the lookups then
/// share a theme loaded since, which finds nothing to refresh.
class IconThemeLookup {
  IconThemeLookup._(
    this._theme,
    this._changeTimes,
    this._load,
    this._readChangeTimes,
    this._now,
  ) : _lastCheck = _now();

  /// Loads the theme with [load]; [readChangeTimes] tells when the icon
  /// directories last changed (see [directoryChangeTimes]).
  static Future<IconThemeLookup> create({
    required Future<FreedesktopIconTheme> Function() load,
    required Map<String, DateTime> Function() readChangeTimes,
    DateTime Function() now = DateTime.now,
  }) async {
    // Read before the load: a change during it is then seen as one since.
    final changeTimes = readChangeTimes();
    return IconThemeLookup._(
      await load(),
      changeTimes,
      load,
      readChangeTimes,
      now,
    );
  }

  /// How often the directories are checked, at most. No longer than the
  /// theme's own interval (over five seconds without a lookup), so that a
  /// change is always noticed here first.
  static const _checkInterval = Duration(seconds: 5);

  final Future<FreedesktopIconTheme> Function() _load;
  final Map<String, DateTime> Function() _readChangeTimes;
  final DateTime Function() _now;

  FreedesktopIconTheme _theme;
  Map<String, DateTime> _changeTimes;
  DateTime _lastCheck;

  /// The load in progress, which every lookup made meanwhile waits for.
  Future<void>? _reloading;

  Future<File?> findIcon(IconQuery query) async {
    _reloadIfChanged();
    if (_reloading case final reloading?) {
      await reloading;
    }
    return _theme.findIcon(query);
  }

  void _reloadIfChanged() {
    final now = _now();
    if (_reloading != null || now.difference(_lastCheck) < _checkInterval) {
      return;
    }
    _lastCheck = now;
    final changeTimes = _readChangeTimes();
    if (const MapEquality<String, DateTime>().equals(
      changeTimes,
      _changeTimes,
    )) {
      return;
    }
    _reloading = _reload(changeTimes).whenComplete(() => _reloading = null);
  }

  Future<void> _reload(Map<String, DateTime> changeTimes) async {
    _theme = await _load();
    _changeTimes = changeTimes;
  }
}
