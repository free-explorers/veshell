import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/shared/mpris/provider/mpris_manager.dart';
import 'package:shell/window/model/window_id.serializable.dart';

part 'browser_media.g.dart';

/// The tile of each player that is a page's, by the player's bus name.
///
/// WebKit gives each page that plays a player of its own, but does not say
/// which page it is of: one that starts to play is the page's that started to
/// be heard last, among those without a player.
@Riverpod(keepAlive: true)
class BrowserMedia extends _$BrowserMedia {
  /// See [BrowserPage.player].
  var _player = '';

  /// The tiles heard now, the last to start at the end.
  var _heard = <ApplicationTileId>[];

  @override
  IMap<String, ApplicationTileId> build() {
    final subscription = ref.watch(browserEventsProvider).listen((event) {
      if (event case BrowserPageChangedMessage(:final tileId, :final page)) {
        _player = page.player;
        _onPage(
          ApplicationTileId(tileId),
          isPlaying: page.isPlayingAudio && !page.hasCrashed,
        );
      }
    });
    ref
      ..onDispose(subscription.cancel)
      ..listen(mprisManagerProvider, (_, _) => _match());
    return const IMapConst({});
  }

  void _onPage(ApplicationTileId tile, {required bool isPlaying}) {
    if (isPlaying == _heard.contains(tile)) {
      return;
    }
    _heard = [
      for (final other in _heard)
        if (other != tile) other,
      if (isPlaying) tile,
    ];
    _match();
  }

  void _match() {
    final players = ref.read(mprisManagerProvider).value?.players;
    if (players == null || _player.isEmpty) {
      return;
    }
    var matched = state.removeWhere((busName, _) => players[busName] == null);
    for (final player in players.values) {
      if (!player.isPlaying ||
          !player.playerName.startsWith(_player) ||
          matched.containsKey(player.busName)) {
        continue;
      }
      final tile = _heard
          .where((tile) => !matched.containsValue(tile))
          .lastOrNull;
      if (tile != null) {
        matched = matched.add(player.busName, tile);
      }
    }
    if (matched != state) {
      state = matched;
    }
  }
}
