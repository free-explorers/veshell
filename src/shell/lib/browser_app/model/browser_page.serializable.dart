import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';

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

    /// A private page's icon, a PNG in base64, which has no file: only its open
    /// tab shows it, and nothing saves it.
    @Default('') String faviconData,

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

    /// The page is heard.
    @Default(false) bool isPlayingAudio,

    /// What the names of the pages' media players start with on the session
    /// bus, after `org.mpris.MediaPlayer2.`.
    @Default('') String player,

    /// The site (`https://example.org`) whose page shows a login to fill;
    /// empty otherwise.
    @Default('') String loginOrigin,
    @Default(false) bool loginIsCode,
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

/// The page of [tileId] opened [url] in one of its own (a `target=_blank` link,
/// `window.open`), which waits for tile [openedTileId]: `page_opened`.
@freezed
abstract class BrowserPageOpenedMessage
    with _$BrowserPageOpenedMessage
    implements BrowserEvent {
  factory BrowserPageOpenedMessage({
    required String tileId,
    required String openedTileId,
    required String url,
  }) = _BrowserPageOpenedMessage;

  factory BrowserPageOpenedMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserPageOpenedMessageFromJson(json);
}

/// The page of [tileId] closed itself (`window.close`): `page_closed`.
@freezed
abstract class BrowserPageClosedMessage
    with _$BrowserPageClosedMessage
    implements BrowserEvent {
  factory BrowserPageClosedMessage({required String tileId}) =
      _BrowserPageClosedMessage;

  factory BrowserPageClosedMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserPageClosedMessageFromJson(json);
}

/// A Browser tile's page asks the user something and waits for the answer to
/// [id]: `asked`. [origin] is the site that asks
/// (`https://example.org`).
@freezed
abstract class BrowserAskedMessage
    with _$BrowserAskedMessage
    implements BrowserEvent {
  factory BrowserAskedMessage({
    required String tileId,
    required int id,
    required String origin,
    required BrowserAsk ask,
  }) = _BrowserAskedMessage;

  factory BrowserAskedMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserAskedMessageFromJson(json);
}

/// What a page asked under [id] needs no answer any more (it went, or took its
/// question back): `ask_withdrawn`.
@freezed
abstract class BrowserAskWithdrawnMessage
    with _$BrowserAskWithdrawnMessage
    implements BrowserEvent {
  factory BrowserAskWithdrawnMessage({
    required String tileId,
    required int id,
  }) = _BrowserAskWithdrawnMessage;

  factory BrowserAskWithdrawnMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserAskWithdrawnMessageFromJson(json);
}

/// A Browser tile's page shows a notification: `notified`.
@freezed
abstract class BrowserNotifiedMessage
    with _$BrowserNotifiedMessage
    implements BrowserEvent {
  factory BrowserNotifiedMessage({
    required String tileId,
    required int id,
    required String origin,
    required String title,
    required String body,
  }) = _BrowserNotifiedMessage;

  factory BrowserNotifiedMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserNotifiedMessageFromJson(json);
}

/// The page took its notification [id] back: `notification_closed`.
@freezed
abstract class BrowserNotificationClosedMessage
    with _$BrowserNotificationClosedMessage
    implements BrowserEvent {
  factory BrowserNotificationClosedMessage({
    required String tileId,
    required int id,
  }) = _BrowserNotificationClosedMessage;

  factory BrowserNotificationClosedMessage.fromJson(
    Map<String, dynamic> json,
  ) => _$BrowserNotificationClosedMessageFromJson(json);
}

/// What became of a [BrowserDownload].
enum BrowserDownloadStatus { running, finished, failed, cancelled }

/// A file a page downloads: see `DownloadState` in
/// `src/embedder/browser/ipc.rs`.
@freezed
abstract class BrowserDownload with _$BrowserDownload {
  const factory BrowserDownload({
    required String id,

    /// Where it is saved: an empty file until it finished.
    required String path,

    /// The bytes received so far.
    required int received,

    /// Those to receive; 0 while the server does not say.
    required int total,
    required BrowserDownloadStatus status,

    /// A private page's: its name is told nowhere it would stay.
    @Default(false) bool private,
  }) = _BrowserDownload;
  const BrowserDownload._();

  factory BrowserDownload.fromJson(Map<String, dynamic> json) =>
      _$BrowserDownloadFromJson(json);

  bool get isRunning => status == BrowserDownloadStatus.running;
}

/// A download of a page started, went on, or ended: `download_changed`.
@freezed
abstract class BrowserDownloadChangedMessage
    with _$BrowserDownloadChangedMessage
    implements BrowserEvent {
  factory BrowserDownloadChangedMessage({
    required String tileId,
    required BrowserDownload download,
  }) = _BrowserDownloadChangedMessage;

  factory BrowserDownloadChangedMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserDownloadChangedMessageFromJson(json);
}

/// Where a page's login field is in the page's window, in its logical pixels
/// from its corner, whatever the page's zoom or pinch (`LoginField` in
/// `src/embedder/browser/ipc.rs`).
@freezed
abstract class BrowserLoginField with _$BrowserLoginField {
  const factory BrowserLoginField({
    required double x,
    required double y,
    required double width,
    required double height,
  }) = _BrowserLoginField;

  factory BrowserLoginField.fromJson(Map<String, dynamic> json) =>
      _$BrowserLoginFieldFromJson(json);
}

/// The login field the user clicked in, for the accounts below it, or
/// nothing once it lost the focus, was typed in, or shows the page's own
/// suggestions: `login_field`.
@freezed
abstract class BrowserLoginFieldMessage
    with _$BrowserLoginFieldMessage
    implements BrowserEvent {
  factory BrowserLoginFieldMessage({
    required String tileId,
    BrowserLoginField? field,
  }) = _BrowserLoginFieldMessage;

  factory BrowserLoginFieldMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserLoginFieldMessageFromJson(json);
}

/// The keys of the accounts below a login field, pressed in the field.
enum BrowserLoginKey { down, up, enter, escape }

/// A key the user pressed in the login field for the accounts below it:
/// `login_key`.
@freezed
abstract class BrowserLoginKeyMessage
    with _$BrowserLoginKeyMessage
    implements BrowserEvent {
  factory BrowserLoginKeyMessage({
    required String tileId,
    required BrowserLoginKey key,
  }) = _BrowserLoginKeyMessage;

  factory BrowserLoginKeyMessage.fromJson(Map<String, dynamic> json) =>
      _$BrowserLoginKeyMessageFromJson(json);
}
