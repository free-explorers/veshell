import 'package:shell/launcher/model/launcher_item.dart';

/// What a launcher's grid lists (see
/// `docs/specifications/application_launcher.md`). The names are saved with
/// the workspace.
enum LauncherFilter {
  all,
  applications,
  sites,
  folders;

  /// Whether the grid lists [item].
  bool lists(LauncherItem item) => switch (this) {
    all => true,
    applications => item is LauncherApplication,
    sites => item is LauncherSite,
    folders => item is LauncherFolder,
  };

  /// Whether a bookmark may be added from the grid: it would show in it.
  bool get showsBookmarks => this != applications;
}
