import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/overview/helm/control_panel/media_player/widget/mpris_artwork.dart';
import 'package:shell/overview/helm/control_panel/media_player/widget/mpris_seek_bar.dart';
import 'package:shell/shared/mpris/model/mpris_loop_status.dart';
import 'package:shell/shared/mpris/model/mpris_player.dart';
import 'package:shell/shared/mpris/model/mpris_track.dart';
import 'package:shell/shared/mpris/provider/mpris_manager.dart';
import 'package:shell/shared/widget/horizontal_scrim.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/window_navigator.dart';
import 'package:shell/window/widget/window_icon.dart';

/// The media control card, or `null` when no player is on the session bus.
///
/// Returned as a section so the hosting `PanelColumn` can omit it entirely
/// when there is nothing to play. The header leads with the player's
/// application icon and identity (falling back to a music glyph and "Media");
/// with several players running it also offers a switcher, and until one is
/// picked the control follows whichever player is actually playing.
Widget? mediaPlayerSection(WidgetRef ref) {
  final state = ref.watch(mprisManagerProvider).value;
  final player = state?.activePlayer;
  if (player == null || state == null) {
    return null;
  }
  // Its own layer: the playing track animates (the seek bar's wave, its
  // progress) without repainting the cards around it.
  return RepaintBoundary(
    child: _MediaCard(player: player, players: state.playerList),
  );
}

/// Laid out like a phone's media player: the track's art fills the card under
/// a scrim and gives it its colours, the title and artist sit next to a large
/// play/pause button, and previous and next flank the progress bar, with
/// shuffle and repeat at the ends of that row.
class _MediaCard extends HookWidget {
  const _MediaCard({required this.player, required this.players});

  final MprisPlayer player;
  final List<MprisPlayer> players;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final player = this.player.copyWith(track: _useShownTrack(this.player));
    final artUrl = player.track.artUrl;
    final artwork = useMemoized(() => mprisArtworkImage(artUrl), [artUrl]);
    final artScheme = useFuture(
      useMemoized(
        () => artwork == null
            ? Future<ColorScheme?>.value()
            : ColorScheme.fromImageProvider(
                provider: artwork,
                brightness: Brightness.dark,
              ).then<ColorScheme?>((scheme) => scheme, onError: (_) => null),
        [artwork],
      ),
    ).data;

    final content = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MediaHeader(player: player, players: players),
          const SizedBox(height: 8),
          _NowPlaying(player: player),
          const SizedBox(height: 4),
          _TransportRow(player: player),
        ],
      ),
    );

    if (artwork == null) {
      return Card(clipBehavior: Clip.antiAlias, child: content);
    }

    // Over the art, the card takes a dark scheme seeded from it (the theme's
    // own until the art is read), so the text and controls stay legible.
    final scheme =
        artScheme ??
        ColorScheme.fromSeed(
          seedColor: theme.colorScheme.primary,
          brightness: Brightness.dark,
        );
    final artTheme = theme.copyWith(
      colorScheme: scheme,
      textTheme: theme.textTheme.apply(
        bodyColor: scheme.onSurface,
        displayColor: scheme.onSurface,
      ),
      iconTheme: theme.iconTheme.copyWith(color: scheme.onSurface),
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      color: scheme.surfaceContainerHigh,
      child: Stack(
        children: [
          Positioned.fill(
            // Players send small art (Brave: 150 px), stretched several
            // times over: blurred, it is a backdrop rather than pixels.
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: 6,
                sigmaY: 6,
                tileMode: TileMode.clamp,
              ),
              child: Image(
                image: artwork,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          ),
          Positioned.fill(
            // Darker under the text, lighter towards the button.
            child: HorizontalScrim(
              begin: scheme.surface.withValues(alpha: 0.9),
              end: scheme.surface.withValues(alpha: 0.55),
            ),
          ),
          Theme(data: artTheme, child: content),
        ],
      ),
    );
  }
}

/// How long the card keeps the last track while its player names none.
const _trackGap = Duration(seconds: 2);

/// The track the card shows for [player]: its own, or, while the player's
/// metadata is empty between two tracks, the last one it named, for up to
/// [_trackGap]. The card then does not flash "Nothing playing" and lose its
/// art on every track change.
MprisTrack _useShownTrack(MprisPlayer player) {
  final track = player.track;
  // The last track the player named, and how many it has named: a gap
  // expires for the track it followed only.
  final last = useRef<({String busName, MprisTrack track, int count})?>(null);
  final named = last.value;
  if (!track.isEmpty && (named == null || named.track != track)) {
    last.value = (
      busName: player.busName,
      track: track,
      count: (named?.count ?? 0) + 1,
    );
  }
  final held = last.value;
  final expired = useState<int?>(null);
  useEffect(() {
    if (!track.isEmpty || held == null) return null;
    final timer = Timer(_trackGap, () => expired.value = held.count);
    return timer.cancel;
  }, [track, held]);
  // Another player's track is no stand-in.
  return track.isEmpty &&
          held != null &&
          held.busName == player.busName &&
          expired.value != held.count
      ? held.track
      : track;
}

class _MediaHeader extends ConsumerWidget {
  const _MediaHeader({required this.player, required this.players});

  /// The active player, whose icon and identity head the card.
  final MprisPlayer player;

  /// Every known player, for the switcher.
  final List<MprisPlayer> players;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // A page of the shell's browser plays in a tile: it names the player.
    final tileId = nativeTileOfPlayer(ref, player);
    final tile = tileId == null
        ? null
        : ref.watch(applicationTileStateProvider(tileId));
    final identity = player.identity;
    // Several pages may play: each is told by its tile's title.
    final titles = {
      for (final candidate in players)
        if (nativeTileOfPlayer(ref, candidate) case final tile?)
          candidate.busName: ?ref.watch(
            applicationTileStateProvider(
              tile,
            ).select((tile) => tile.properties.title),
          ),
    };
    return Row(
      children: [
        SizedBox.square(
          dimension: 20,
          child: tile != null
              ? WindowIcon(window: tile)
              : AppIconById(
                  id: player.iconId,
                  fallback: ShellIcon(
                    MdiIcons.musicNote,
                    color: theme.colorScheme.primary,
                  ),
                ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            identity.isEmpty ? context.l10n.media : identity,
            style: theme.textTheme.labelLarge,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (tileId != null || player.canRaise)
          IconButton(
            tooltip: context.l10n.bringToFront,
            visualDensity: VisualDensity.compact,
            onPressed: tileId != null
                ? () => ref.read(windowNavigatorProvider)(tileId)
                : ref.read(mprisManagerProvider.notifier).raise,
            icon: const ShellIcon(MdiIcons.openInNew),
          ),
        if (players.length > 1)
          PopupMenuButton<String>(
            tooltip: context.l10n.switchPlayer,
            icon: const ShellIcon(MdiIcons.playlistMusic),
            initialValue: player.busName,
            onSelected: (busName) =>
                ref.read(mprisManagerProvider.notifier).selectPlayer(busName),
            itemBuilder: (context) => [
              for (final candidate in players)
                PopupMenuItem(
                  value: candidate.busName,
                  child: Row(
                    children: [
                      ShellIcon(
                        candidate.busName == player.busName
                            ? MdiIcons.check
                            : MdiIcons.musicNote,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          titles[candidate.busName] ??
                              (candidate.identity.isEmpty
                                  ? candidate.busName
                                  : candidate.identity),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

/// The title and artist, with play/pause on their right.
class _NowPlaying extends StatelessWidget {
  const _NowPlaying({required this.player});

  final MprisPlayer player;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final track = player.track;
    final subtitle = track.displaySubtitle.isNotEmpty
        ? track.displaySubtitle
        : player.identity;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  track.displayTitle ?? context.l10n.nothingPlaying,
                  style: theme.textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _PlayPauseButton(player: player),
        ],
      ),
    );
  }
}

/// A large play/pause button: a rounded square while playing, a circle while
/// paused, morphing between the two.
class _PlayPauseButton extends ConsumerWidget {
  const _PlayPauseButton({required this.player});

  static const double _size = 56;

  final MprisPlayer player;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final playing = player.isPlaying;
    final enabled =
        player.canControl && (playing ? player.canPause : player.canPlay);
    return Tooltip(
      message: playing ? context.l10n.pause : context.l10n.play,
      child: Material(
        color: enabled
            ? scheme.primary
            : scheme.onSurface.withValues(alpha: 0.12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(playing ? 16 : _size / 2),
        ),
        clipBehavior: Clip.antiAlias,
        animationDuration: const Duration(milliseconds: 250),
        child: InkWell(
          onTap: enabled
              ? ref.read(mprisManagerProvider.notifier).playPause
              : null,
          child: SizedBox.square(
            dimension: _size,
            child: Center(
              child: ShellIcon(
                playing ? MdiIcons.pause : MdiIcons.play,
                size: 32,
                color: enabled
                    ? scheme.onPrimary
                    : scheme.onSurface.withValues(alpha: 0.38),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shuffle, previous, the progress bar, next and repeat. While the bar is
/// dragged, the position dragged to and the track's length take the place of
/// previous and next.
class _TransportRow extends HookConsumerWidget {
  const _TransportRow({required this.player});

  final MprisPlayer player;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(mprisManagerProvider.notifier);
    final enabled = player.canControl;
    final length = player.track.length;
    final dragged = useState<Duration?>(null);
    // A drag the track's end, or the player, cut short is never let go.
    useEffect(() {
      dragged.value = null;
      return null;
    }, [player.busName, player.track.trackId, length, player.canSeek]);
    final position = dragged.value;
    return Row(
      children: [
        if (enabled)
          IconButton(
            tooltip: context.l10n.shuffle,
            visualDensity: VisualDensity.compact,
            isSelected: player.shuffle,
            onPressed: notifier.toggleShuffle,
            icon: const ShellIcon(MdiIcons.shuffle),
          ),
        _TimeOver(
          time: position,
          child: IconButton(
            tooltip: context.l10n.previous,
            visualDensity: VisualDensity.compact,
            onPressed: enabled && player.canGoPrevious
                ? notifier.previous
                : null,
            icon: const ShellIcon(MdiIcons.skipPrevious),
          ),
        ),
        Expanded(
          child: MprisSeekBar(
            player: player,
            dragged: position,
            onDragged: (value) => dragged.value = value,
          ),
        ),
        _TimeOver(
          time: position == null ? null : length,
          child: IconButton(
            tooltip: context.l10n.next,
            visualDensity: VisualDensity.compact,
            onPressed: enabled && player.canGoNext ? notifier.next : null,
            icon: const ShellIcon(MdiIcons.skipNext),
          ),
        ),
        if (enabled)
          IconButton(
            tooltip: context.l10n.repeat,
            visualDensity: VisualDensity.compact,
            isSelected: player.loopStatus != MprisLoopStatus.none,
            onPressed: notifier.cycleLoopStatus,
            icon: ShellIcon(switch (player.loopStatus) {
              MprisLoopStatus.none => MdiIcons.repeatOff,
              MprisLoopStatus.playlist => MdiIcons.repeat,
              MprisLoopStatus.track => MdiIcons.repeatOnce,
            }),
          ),
      ],
    );
  }
}

/// A [time] in the place of [child], in exactly its room: the bar must not
/// move under the pointer dragging it. The child alone without one.
class _TimeOver extends StatelessWidget {
  const _TimeOver({required this.time, required this.child});

  final Duration? time;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final time = this.time;
    return Stack(
      children: [
        Visibility(
          visible: time == null,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: child,
        ),
        if (time != null)
          Positioned.fill(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                formatMediaTime(time),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
