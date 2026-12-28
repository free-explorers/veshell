import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/native_app/model/native_state.dart';

part 'browser_state.serializable.freezed.dart';
part 'browser_state.serializable.g.dart';

/// A Web page: the address it shows, the page's title once known (the tab
/// names it by its title, the address while there is none), its icon (a PNG
/// file), the tile's logo while it has one, and what the page says of itself
/// (site name, description, first paragraph), with its large [icon] when it
/// has one.
///
/// A [private] page keeps none of it: only the address it opens on, until
/// it closes.
///
/// [blockAds] is whether this tile's pages block ads, while the setting
/// (`browser.blockAds`) is on; [thirdPartyCookies] whether they take
/// third-party cookies, while the setting (`browser.cookies`) refuses them.
///
/// An empty [url] is a new page: the Web application's own screen, where an
/// address is typed.
@freezed
abstract class BrowserNativeState
    with _$BrowserNativeState
    implements NativeState {
  const factory BrowserNativeState({
    @Default('') String url,
    @Default('') String title,
    @Default('') String favicon,
    @Default(false) bool private,
    @Default(true) bool blockAds,
    @Default(false) bool thirdPartyCookies,
    @Default('') String siteName,
    @Default('') String description,
    @Default('') String excerpt,
    @Default('') String icon,
  }) = _BrowserNativeState;

  factory BrowserNativeState.fromJson(Map<String, dynamic> json) =>
      _$BrowserNativeStateFromJson(json);
}
