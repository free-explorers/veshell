import 'dart:io';

import 'package:collection/collection.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';

/// Finds icons in a [FreedesktopIconTheme], indexed again once the icon
/// directories have changed: one time, however many lookups wait for it.
///
/// [FreedesktopIconTheme.findIcon] refreshes itself too, but for each lookup
/// on its own, and without recording that it did. The launcher looks up every
/// application at once, so after a change to an icon directory its first
/// opening indexed the whole theme a hundred times over, on every core, and
/// froze the system. Here the change is noticed first, and the lookups then
/// share a theme loaded since, which finds nothing to refresh. Once the package
/// does this itself, this class can go.
class IconThemeLookup {
  IconThemeLookup._(
    this._theme,
    this._changeTimes,
    this._load,
    this._directories,
    this._now,
  ) : _lastCheck = _now();

  /// Loads the theme with [load], and again once one of [directories] (those
  /// the package looks for icons in) has changed.
  static Future<IconThemeLookup> create({
    required Future<FreedesktopIconTheme> Function() load,
    required List<String> directories,
    DateTime Function() now = DateTime.now,
  }) async {
    // Read before the load: a change during it is then seen as one since.
    final changeTimes = _readChangeTimes(directories);
    return IconThemeLookup._(await load(), changeTimes, load, directories, now);
  }

  /// How often the directories are checked, at most. No longer than the
  /// theme's own interval (over five seconds without a lookup), so that a
  /// change is always noticed here first.
  static const _checkInterval = Duration(seconds: 5);

  final Future<FreedesktopIconTheme> Function() _load;
  final List<String> _directories;
  final DateTime Function() _now;

  FreedesktopIconTheme _theme;
  Map<String, DateTime> _changeTimes;

  /// `null` after a failed load, for the next lookup to try again.
  DateTime? _lastCheck;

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
    final lastCheck = _lastCheck;
    if (_reloading != null ||
        (lastCheck != null && now.difference(lastCheck) < _checkInterval)) {
      return;
    }
    _lastCheck = now;
    final changeTimes = _readChangeTimes(_directories);
    if (const MapEquality<String, DateTime>().equals(
      changeTimes,
      _changeTimes,
    )) {
      return;
    }
    _reloading = _reload(changeTimes).whenComplete(() => _reloading = null);
  }

  /// When each of the existing [directories] last changed, by path.
  static Map<String, DateTime> _readChangeTimes(List<String> directories) => {
    for (final path in directories)
      if (FileStat.statSync(path) case final stat
          when stat.type == FileSystemEntityType.directory)
        path: stat.changed,
  };

  Future<void> _reload(Map<String, DateTime> changeTimes) async {
    try {
      _theme = await _load();
    } on Object {
      // Until a load succeeds, no lookup may reach the outdated theme, which
      // would refresh itself for each of them.
      _lastCheck = null;
      rethrow;
    }
    _changeTimes = changeTimes;
  }
}
