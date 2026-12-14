import 'package:freezed_annotation/freezed_annotation.dart';

part 'browser_page.serializable.freezed.dart';
part 'browser_page.serializable.g.dart';

/// What the Browser's helper (`src/embedder/browser/`) says of a page.
@freezed
abstract class BrowserPage with _$BrowserPage {
  const factory BrowserPage({
    @Default('') String uri,
    @Default('') String title,
    @Default(0) double progress,
    @Default(false) bool isLoading,
    @Default(false) bool canGoBack,
    @Default(false) bool canGoForward,

    /// The page's icon: a PNG in the user's cache, named after its content;
    /// empty while it has none.
    @Default('') String favicon,

    /// What the page says of itself once loaded (empty while loading, and
    /// for a private page): see `PageState` in `src/embedder/browser/ipc.rs`.
    @Default('') String siteName,
    @Default('') String description,
    @Default('') String excerpt,

    /// The page's large icon (an SVG, else a PNG of at least 96 pixels),
    /// once fetched after its load; empty when it has none.
    @Default('') String icon,

    /// The page's web process, or the whole helper, crashed or was killed:
    /// the tile offers to reload it, the rest of the session is unaffected.
    @Default(false) bool hasCrashed,
  }) = _BrowserPage;

  factory BrowserPage.fromJson(Map<String, dynamic> json) =>
      _$BrowserPageFromJson(json);
}

/// What the compositor tells the shell about a page, on `veshell/browser`:
/// each event names the page's tile.
sealed class BrowserEvent {
  String get tileId;
}

/// A Browser tile's page changed (`page_changed`).
@freezed
abstract class BrowserPageChangedMessage
    with _$BrowserPageChangedMessage
    implements BrowserEvent {
  factory BrowserPageChangedMessage({
    required String tileId,
    required BrowserPage page,
  }) = _BrowserPageChangedMessage;

  factory BrowserPageChangedMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserPageChangedMessageFromJson(json);
}

/// A Browser tile's page asked for the address entry from its keyboard
/// (`Ctrl+L`, `F6`): `address_requested`.
@freezed
abstract class BrowserAddressRequestedMessage
    with _$BrowserAddressRequestedMessage
    implements BrowserEvent {
  factory BrowserAddressRequestedMessage({required String tileId}) =
      _BrowserAddressRequestedMessage;

  factory BrowserAddressRequestedMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserAddressRequestedMessageFromJson(json);
}

/// A Browser tile's page asked for [url] in a new tile next to its own (a
/// link opened with the middle button, `Ctrl`, *Open link in new tab*,
/// `target=_blank`, `window.open`): `new_tile_requested`.
@freezed
abstract class BrowserNewTileRequestedMessage
    with _$BrowserNewTileRequestedMessage
    implements BrowserEvent {
  factory BrowserNewTileRequestedMessage({
    required String tileId,
    required String url,
  }) = _BrowserNewTileRequestedMessage;

  factory BrowserNewTileRequestedMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserNewTileRequestedMessageFromJson(json);
}
