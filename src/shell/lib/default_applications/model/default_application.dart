import 'package:shell/native_app/native_applications.dart';

/// What the user chooses an application for: it opens it for every other
/// application (see `docs/specifications/default_applications.md`).
enum DefaultApplication {
  /// Links, and pages kept as files.
  webBrowser([
    'x-scheme-handler/http',
    'x-scheme-handler/https',
    'text/html',
    'application/xhtml+xml',
  ]),

  /// Folders.
  fileManager(['inode/directory']);

  const DefaultApplication(this.mimeTypes);

  /// What it opens; an application can be chosen when it declares the first.
  final List<String> mimeTypes;

  /// Where the chosen application's desktop-file id is stored.
  String get settingPath => 'defaultApplications.$name';

  /// The shell's own application, unless the user chose another.
  String get nativeId =>
      nativeApplications.firstWhere((app) => app.defaultFor == this).appId;
}
