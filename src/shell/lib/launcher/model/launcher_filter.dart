/// What a launcher's grid lists (see
/// `docs/specifications/application_launcher.md`). The names are saved with
/// the workspace.
enum LauncherFilter {
  all,
  applications,
  sites,
  folders;

  /// Whether a bookmark may be added from the grid: it would show in it.
  bool get showsBookmarks => this != applications;
}
