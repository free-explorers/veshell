import 'package:freezed_annotation/freezed_annotation.dart';

part 'file_preview.freezed.dart';

/// What the overview's preview slot renders for the selected path.
@freezed
sealed class FilePreview with _$FilePreview {
  /// Decoded text, possibly truncated to a prefix.
  const factory FilePreview.text({
    required String content,
    required bool isTruncated,
  }) = TextFilePreview;

  /// A raster image Flutter can decode.
  const factory FilePreview.image({required String path}) = ImageFilePreview;

  /// An SVG image, rendered through `flutter_svg`.
  const factory FilePreview.svg({required String path}) = SvgFilePreview;

  /// A binary file: a hex dump of its first bytes.
  const factory FilePreview.binary({
    required String hexDump,
    required int size,
  }) = BinaryFilePreview;

  /// A PDF: its first [pages] rendered as images, out of [pageCount].
  const factory FilePreview.document({
    required List<String> pages,
    required int pageCount,
  }) = DocumentFilePreview;

  /// A document's content as Markdown (an office or OpenDocument file, an
  /// EPUB, or a Markdown file itself), possibly truncated.
  const factory FilePreview.markdown({
    required String content,
    required bool isTruncated,
  }) = MarkdownFilePreview;

  /// A video or audio file at [path], which the preview plays: a [poster]
  /// frame (a video's, or an audio file's embedded cover) and what its
  /// streams and tags say.
  const factory FilePreview.media({
    required String path,
    required String name,
    required bool isVideo,
    String? poster,
    Duration? duration,
    int? width,
    int? height,
    String? title,
    String? artist,
    String? album,
    @Default(<String>[]) List<String> codecs,
  }) = MediaFilePreview;

  /// An archive: its first [entries] (folders end with `/`), and whether
  /// more were left out.
  const factory FilePreview.archive({
    required List<String> entries,
    required bool isTruncated,
  }) = ArchiveFilePreview;

  /// A font file: a sample set in it.
  const factory FilePreview.font({required String path, required String name}) =
      FontFilePreview;

  /// Nothing renderable: show size and modification time.
  const factory FilePreview.metadata({
    required String name,
    required int size,
    required DateTime modified,
  }) = MetadataFilePreview;

  /// A directory: a small summary.
  const factory FilePreview.directory({
    required String name,
    required int entryCount,
  }) = DirectoryFilePreview;

  /// The path could not be read.
  const factory FilePreview.error({required String message}) = ErrorFilePreview;
}
