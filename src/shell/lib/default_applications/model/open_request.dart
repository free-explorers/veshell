/// What another application opens in the shell's own ones, as the compositor
/// hands it over (`src/embedder/open_request/`).
class OpenRequest {
  const OpenRequest({
    required this.uris,
    this.appId,
    this.select = false,
    this.originMetaWindowId,
  });

  factory OpenRequest.fromJson(Map<String, dynamic> json) => OpenRequest(
    appId: json['appId'] as String?,
    uris: [
      for (final uri in json['uris'] as List) ?Uri.tryParse(uri as String),
    ],
    select: json['select'] as bool? ?? false,
    originMetaWindowId: json['originMetaWindowId'] as String?,
  );

  /// The shell's application asked for; null for the user's file manager.
  final String? appId;

  final List<Uri> uris;

  /// Shows each file selected in its folder, rather than what it holds.
  final bool select;

  /// The window the user acted in, when the application told.
  final String? originMetaWindowId;

  /// The addresses to open: of several files selected in one folder, only the
  /// first, as one window of the folder shows them all.
  Iterable<Uri> get targets {
    if (!select) {
      return uris.toSet();
    }
    final folders = <Uri>{};
    return uris.where((uri) => folders.add(uri.resolve('.')));
  }
}
