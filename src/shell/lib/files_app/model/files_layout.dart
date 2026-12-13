/// The arrangement of a Files tile, chosen from the **tile's** width, not the
/// screen's: a Files tile can be narrow on a large screen, in a three-way
/// split.
enum FilesLayout {
  /// One list; entering a folder replaces it, and a file's preview opens
  /// full-tile over it.
  narrow,

  /// The current folder and the preview.
  medium,

  /// The parent folder, the current folder and the preview.
  wide,
}

/// Below this width a tile shows one list (Material's compact window class).
const filesMediumMinWidth = 600.0;

/// From this width a tile also shows the parent folder.
const filesWideMinWidth = 1000.0;

/// The layout of a Files tile [width] logical pixels wide.
FilesLayout filesLayoutFor(double width) {
  if (width < filesMediumMinWidth) {
    return FilesLayout.narrow;
  }
  if (width < filesWideMinWidth) {
    return FilesLayout.medium;
  }
  return FilesLayout.wide;
}

/// Height of a row under a mouse or touchpad.
const filesPointerRowExtent = 40.0;

/// Height of a row under touch: Material's 48 dp minimum target, plus room.
const filesTouchRowExtent = 56.0;
