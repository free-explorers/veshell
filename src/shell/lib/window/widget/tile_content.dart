import 'package:flutter_hooks/flutter_hooks.dart';

/// What an application tile shows: each swap between them plays the tile's
/// transitions.
enum TileShows {
  /// Its placeholder (or a launch, full tile).
  placeholder,

  /// A native application's content.
  application,

  /// A window: a client's, or a native application's own.
  window,
}

/// What a tile shows, and how it swaps to it (see [useTileContent]).
typedef TileContent = ({
  TileShows shows,

  /// A native application's content is built unseen beneath the
  /// placeholder, to open the window it waits for.
  bool contentHidden,

  /// Whether the tile shows its application (a window, or a native
  /// application's content), for the switcher's key.
  bool showsApplication,

  /// What the tile showed fades out over its window, shown whole at once
  /// beneath it, instead of the card opening onto the window.
  bool crossFades,
});

/// What a tile shows, from one build to the next.
///
/// [hasWindow]: it has a window to show (a client's, or its native
/// application's own). [nativeOpen]: its native application is open.
/// [waitsForWindow]: that application waits for a window of its own, and
/// the tile keeps what it showed meanwhile: its content, or its placeholder
/// (the content then [TileContent.contentHidden]). [starting]: the tiled
/// launcher started it, and it shows its launch full tile: a native
/// application's content, as it has nothing to resume.
///
/// The content handing over to its window, and a launch shown full tile,
/// fade out over the window ([TileContent.crossFades]); remembered from
/// before the window came, so it holds through the swap.
TileContent useTileContent({
  required bool hasWindow,
  required bool nativeOpen,
  required bool waitsForWindow,
  required bool starting,
}) {
  final showsContent = useRef(false);
  final crossFades = useRef(false);
  final waiting = waitsForWindow && !hasWindow;
  if (waiting && starting) {
    showsContent.value = true;
  }
  if (!waiting) {
    showsContent.value = nativeOpen && !hasWindow;
  }
  final contentHidden = waiting && !showsContent.value;
  if (!hasWindow) {
    crossFades.value = starting || (waiting && showsContent.value);
  }
  return (
    shows: hasWindow
        ? TileShows.window
        : nativeOpen && !contentHidden
        ? TileShows.application
        : TileShows.placeholder,
    contentHidden: contentHidden,
    showsApplication: hasWindow || (nativeOpen && !contentHidden),
    crossFades: crossFades.value,
  );
}
