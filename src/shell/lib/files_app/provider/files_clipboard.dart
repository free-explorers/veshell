import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/platform/provider/platform_manager.dart';

part 'files_clipboard.g.dart';

/// Files on the clipboard: their paths, and whether they were cut (a paste
/// moves them) or copied.
typedef ClipboardFiles = ({List<String> paths, bool cut});

/// The clipboard as the Files application uses it: the compositor's, shared
/// with every application, so files copied in another file manager paste
/// here and the other way round.
@Riverpod(keepAlive: true)
class FilesClipboard extends _$FilesClipboard {
  @override
  void build() {}

  /// Puts [paths] on the clipboard, to be moved by the paste when [cut].
  Future<void> write(List<String> paths, {required bool cut}) => ref
      .read(platformManagerProvider.notifier)
      .setClipboardFiles(
        uris: [for (final path in paths) Uri.file(path).toString()],
        paths: paths,
        cut: cut,
      );

  /// The local files on the clipboard, or null when it holds none.
  Future<ClipboardFiles?> read() async {
    final files = await ref
        .read(platformManagerProvider.notifier)
        .fetchClipboardFiles();
    if (files == null) {
      return null;
    }
    final paths = localPathsOfUris(files.uris);
    return paths.isEmpty ? null : (paths: paths, cut: files.cut);
  }
}

/// The local paths among [uris]: `file://` URIs on this machine; any other
/// (a web page, a remote share) cannot be pasted as a file.
List<String> localPathsOfUris(Iterable<String> uris) => [
  for (final uri in uris.map(Uri.tryParse).nonNulls)
    if (uri.scheme == 'file' && (uri.host.isEmpty || uri.host == 'localhost'))
      Uri.decodeComponent(uri.path),
];
