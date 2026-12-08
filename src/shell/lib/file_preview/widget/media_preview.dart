import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_preview/model/file_preview.dart';
import 'package:shell/file_preview/model/media_player.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/media_player/widget/mpris_seek_bar.dart'
    show formatMediaTime;
import 'package:shell/shared/widget/shell_icon.dart';

/// How often a playing file's position is read.
const _pollInterval = Duration(milliseconds: 250);

/// Where the [MediaPreview]s shown in an app take its play/pause key from:
/// the Files app keeps the keyboard on its list, and hands Space to the
/// preview through this. The last preview shown holds it.
class MediaPlaybackKeys {
  final _toggles = <Object, VoidCallback>{};

  /// Whether a preview shown plays or pauses on [togglePlayback].
  bool get hasPlayer => _toggles.isNotEmpty;

  /// Plays or pauses the last preview shown.
  void togglePlayback() => _toggles.values.lastOrNull?.call();
}

/// Gives the [MediaPreview]s below the play/pause key of [keys].
class MediaPlaybackScope extends InheritedWidget {
  const MediaPlaybackScope({
    required this.keys,
    required super.child,
    super.key,
  });

  final MediaPlaybackKeys keys;

  static MediaPlaybackKeys? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<MediaPlaybackScope>()?.keys;

  @override
  bool updateShouldNotify(MediaPlaybackScope oldWidget) =>
      keys != oldWidget.keys;
}

/// A video or audio file: its poster (or cover), its details, and a player.
/// The file is opened in the compositor's player on the first play, and
/// closed when the preview goes (the selection moved on).
class MediaPreview extends HookWidget {
  const MediaPreview({required this.media, super.key});

  final MediaFilePreview media;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final player = useState<MediaPlayer?>(null);
    final playerState = useState<MediaPlayerState?>(null);
    final failed = useState(false);
    final opening = useRef<Future<MediaPlayer?>?>(null);
    final dragged = useState<Duration?>(null);
    final poll = useRef<Timer?>(null);

    // One player per file, closed with the preview.
    useEffect(() {
      return () {
        poll.value?.cancel();
        unawaited(player.value?.close());
      };
    }, [media.path]);

    Future<void> refresh() async {
      final current = player.value;
      if (current == null) {
        return;
      }
      try {
        final state = await current.state();
        if (!context.mounted || player.value != current) {
          return;
        }
        playerState.value = state;
        failed.value = state?.error != null;
      } on PlatformException {
        failed.value = true;
      }
    }

    Future<MediaPlayer?> ensurePlayer() => opening.value ??= () async {
      try {
        final opened = await MediaPlayer.open(media.path);
        if (!context.mounted) {
          await opened.close();
          return null;
        }
        player.value = opened;
        poll.value = Timer.periodic(_pollInterval, (_) => refresh());
        return opened;
      } on PlatformException {
        if (context.mounted) {
          failed.value = true;
        }
        return null;
      }
    }();

    final state = playerState.value;
    final isPlaying = state?.isPlaying ?? false;

    Future<void> togglePlay() async {
      final current = await ensurePlayer();
      if (current == null) {
        return;
      }
      if (isPlaying) {
        await current.pause();
      } else {
        await current.play();
      }
      await refresh();
    }

    // The play/pause key of the app showing it, while it can play.
    final latestToggle = useRef(togglePlay)..value = togglePlay;
    final keys = MediaPlaybackScope.maybeOf(context);
    final canPlay = !failed.value;
    useEffect(() {
      if (keys == null || !canPlay) {
        return null;
      }
      final token = Object();
      keys._toggles[token] = () => unawaited(latestToggle.value());
      return () => keys._toggles.remove(token);
    }, [keys, canPlay]);

    Future<void> seek(Duration position) async {
      final current = await ensurePlayer();
      await current?.seek(position);
      await refresh();
    }

    final duration = state?.duration ?? media.duration;
    final position = dragged.value ?? state?.position ?? Duration.zero;
    final icon = media.isVideo ? MdiIcons.movieOpenOutline : MdiIcons.music;
    final details = [
      if ((media.width, media.height) case (final int width, final int height))
        '$width × $height',
      ...media.codecs,
    ].join(' · ');
    final subtitle = [?media.artist, ?media.album].join(' · ');

    Widget picture() {
      final current = player.value;
      if (media.isVideo &&
          current != null &&
          state?.width != null &&
          state?.height != null) {
        return AspectRatio(
          aspectRatio: state!.width! / state.height!,
          child: Texture(textureId: current.textureId),
        );
      }
      final fallback = ShellIcon(
        icon,
        size: 96,
        color: theme.colorScheme.primary,
      );
      return switch (media.poster) {
        final poster? => Image.file(
          File(poster),
          fit: BoxFit.contain,
          errorBuilder: (context, error, stackTrace) => fallback,
        ),
        null => fallback,
      };
    }

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: GestureDetector(
                  // A click on the picture plays or pauses, as in a player.
                  onTap: failed.value ? null : togglePlay,
                  child: picture(),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            media.title ?? media.name,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
          ],
          if (details.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              details,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (failed.value)
            Text(
              context.l10n.cannotPlayMedia,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            )
          else
            Row(
              children: [
                _PlayPauseButton(isPlaying: isPlaying, onPressed: togglePlay),
                const SizedBox(width: 8),
                _Time(position),
                Expanded(
                  child: Slider(
                    // The 2024 slider, like the Helm's media control's.
                    // ignore: deprecated_member_use
                    year2023: false,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    value: duration == null
                        ? 0
                        : position.inMilliseconds
                              .clamp(0, duration.inMilliseconds)
                              .toDouble(),
                    max: duration == null || duration == Duration.zero
                        ? 1
                        : duration.inMilliseconds.toDouble(),
                    onChanged: duration == null
                        ? null
                        : (value) => dragged.value = Duration(
                            milliseconds: value.round(),
                          ),
                    onChangeEnd: duration == null
                        ? null
                        : (value) async {
                            await seek(Duration(milliseconds: value.round()));
                            dragged.value = null;
                          },
                  ),
                ),
                _Time(duration),
              ],
            ),
        ],
      ),
    );
  }
}

class _Time extends StatelessWidget {
  const _Time(this.time);

  final Duration? time;

  @override
  Widget build(BuildContext context) {
    return Text(
      time == null ? '-:--' : formatMediaTime(time!),
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

/// Play or pause: a rounded square while playing, a circle while paused, as
/// in the Helm's media control.
class _PlayPauseButton extends StatelessWidget {
  const _PlayPauseButton({required this.isPlaying, required this.onPressed});

  static const double _size = 48;

  final bool isPlaying;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: isPlaying ? context.l10n.pause : context.l10n.play,
      child: Material(
        color: scheme.primary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(isPlaying ? 14 : _size / 2),
        ),
        clipBehavior: Clip.antiAlias,
        animationDuration: const Duration(milliseconds: 250),
        child: InkWell(
          onTap: onPressed,
          child: SizedBox.square(
            dimension: _size,
            child: Center(
              child: ShellIcon(
                isPlaying ? MdiIcons.pause : MdiIcons.play,
                size: 28,
                color: scheme.onPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
