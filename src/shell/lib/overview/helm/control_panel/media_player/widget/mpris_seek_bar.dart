import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/mpris/model/mpris_playback_status.dart';
import 'package:shell/shared/mpris/model/mpris_player.dart';
import 'package:shell/shared/mpris/provider/mpris_manager.dart';

/// The track progress bar of the media control, hidden (its room kept) for
/// a track without a length.
///
/// The player reports `Position` only once a second (MPRIS does not stream it),
/// so the bar interpolates from the last sample every 500 ms while playing and
/// snaps to the dragged value while the user seeks.
///
/// While playing, the played part of the bar is a travelling wave, which
/// flattens into a line on pause (and stands still when animations are
/// disabled).
class MprisSeekBar extends HookConsumerWidget {
  const MprisSeekBar({required this.player, this.showTimes = true, super.key});

  final MprisPlayer player;

  /// Whether the elapsed and total times flank the bar.
  final bool showTimes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A track without a length (a live stream) has no progress to show: the
    // bar keeps its room, hidden, so the card keeps its height from one
    // track to the next.
    final trackLength = player.track.length;
    final hasLength = trackLength != null && trackLength > Duration.zero;
    final length = hasLength ? trackLength : const Duration(seconds: 1);

    // The value currently being dragged, or null when following playback.
    final dragging = useState<Duration?>(null);
    // A tick that forces a rebuild as playback advances between position polls.
    final tick = useState(0);

    useEffect(() {
      if (player.playbackStatus != MprisPlaybackStatus.playing) {
        return null;
      }
      final timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
        tick.value++;
      });
      return timer.cancel;
    }, [player.playbackStatus, player.track.trackId]);

    final maxMicros = length.inMicroseconds.toDouble();
    final estimated = player.estimatedPositionAt(DateTime.now());
    final currentMicros = (dragging.value ?? estimated).inMicroseconds
        .toDouble()
        .clamp(0.0, maxMicros);
    final current = Duration(microseconds: currentMicros.round());

    final playing = player.playbackStatus == MprisPlaybackStatus.playing;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final travel = useAnimationController(duration: _wavePeriod);
    final swell = useAnimationController(
      duration: const Duration(milliseconds: 300),
      initialValue: playing ? 1 : 0,
    );
    useEffect(() {
      if (playing && !reduceMotion && hasLength) {
        travel.repeat();
      } else {
        travel.stop();
      }
      if (playing) {
        swell.forward();
      } else {
        swell.reverse();
      }
      return null;
    }, [playing, reduceMotion, hasLength]);

    final labelStyle = Theme.of(context).textTheme.labelSmall;
    final bar = Row(
      children: [
        if (showTimes) Text(_formatDuration(current), style: labelStyle),
        Expanded(
          child: AnimatedBuilder(
            animation: Listenable.merge([travel, swell]),
            builder: (context, slider) => SliderTheme(
              // The current Material slider: a bar thumb set off from the
              // track by gaps, sized down to the thin wave.
              data: SliderTheme.of(context).copyWith(
                trackHeight: _trackThickness,
                thumbSize: WidgetStateProperty.resolveWith(
                  (states) => Size(
                    states.contains(WidgetState.pressed) ||
                            states.contains(WidgetState.focused)
                        ? 2
                        : 4,
                    _thumbHeight,
                  ),
                ),
                trackShape: _WavyTrackShape(
                  phase: travel.value * 2 * math.pi,
                  amplitude: _waveAmplitude * swell.value,
                ),
              ),
              child: slider!,
            ),
            child: Slider(
              // The 2024 slider, like the Helm's other sliders; still opt-in
              // through this deprecated flag in the pinned material_ui.
              // ignore: deprecated_member_use
              year2023: false,
              // Without the times, the bar runs close to its neighbours.
              padding: showTimes
                  ? null
                  : const EdgeInsets.symmetric(horizontal: 12),
              value: currentMicros,
              max: maxMicros,
              onChanged: player.canSeek
                  ? (value) {
                      dragging.value = Duration(microseconds: value.round());
                    }
                  : null,
              onChangeEnd: player.canSeek
                  ? (value) {
                      dragging.value = null;
                      ref
                          .read(mprisManagerProvider.notifier)
                          .seekTo(Duration(microseconds: value.round()));
                    }
                  : null,
            ),
          ),
        ),
        if (showTimes) Text(_formatDuration(length), style: labelStyle),
      ],
    );
    return Visibility(
      visible: hasLength,
      maintainSize: true,
      maintainAnimation: true,
      maintainState: true,
      child: bar,
    );
  }

  /// Formats a duration as `m:ss`, or `h:mm:ss` past the hour.
  String _formatDuration(Duration duration) {
    final totalSeconds = duration.inSeconds;
    final seconds = totalSeconds % 60;
    final minutes = totalSeconds ~/ 60;
    if (minutes < 60) {
      return '$minutes:${seconds.toString().padLeft(2, '0')}';
    }
    final hours = minutes ~/ 60;
    final remainingMinutes = minutes % 60;
    return '$hours:${remainingMinutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }
}

/// How long the wave takes to travel one wavelength.
const _wavePeriod = Duration(milliseconds: 1600);

/// The wave's height on either side of the bar, in logical pixels.
const _waveAmplitude = 3.0;

/// The thickness of the bar's line, in logical pixels.
const _trackThickness = 4.0;

/// The thumb's height, in logical pixels.
const _thumbHeight = 24.0;

/// The wave's length, in logical pixels.
const _waveLength = 24.0;

/// A track whose played part is a sine wave shifted by [phase], [amplitude]
/// high (flat at 0), tapering to the line at both its ends; the rest is a
/// straight line. Both stop the theme's track gap short of the thumb.
class _WavyTrackShape extends SliderTrackShape with BaseSliderTrackShape {
  const _WavyTrackShape({required this.phase, required this.amplitude});

  final double phase;
  final double amplitude;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    required TextDirection textDirection,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final thickness = sliderTheme.trackHeight ?? 4;
    Paint stroke(Color? disabled, Color? enabled) => Paint()
      ..color =
          Color.lerp(disabled, enabled, enableAnimation.value) ??
          const Color(0x00000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness
      ..strokeCap = StrokeCap.round;
    final active = stroke(
      sliderTheme.disabledActiveTrackColor,
      sliderTheme.activeTrackColor,
    );
    final inactive = stroke(
      sliderTheme.disabledInactiveTrackColor,
      sliderTheme.inactiveTrackColor,
    );

    final y = rect.center.dy;
    final thumbX = thumbCenter.dx.clamp(rect.left, rect.right);
    final gap = (sliderTheme.trackGap ?? 0) + thickness / 2;
    final ltr = textDirection == TextDirection.ltr;
    final (playedStart, playedEnd) = ltr
        ? (rect.left, thumbX - gap)
        : (thumbX + gap, rect.right);
    final (restStart, restEnd) = ltr
        ? (thumbX + gap, rect.right)
        : (rect.left, thumbX - gap);

    final canvas = context.canvas;
    if (restEnd > restStart) {
      canvas.drawLine(Offset(restStart, y), Offset(restEnd, y), inactive);
    }
    if (playedEnd <= playedStart) {
      return;
    }
    if (amplitude <= 0) {
      canvas.drawLine(Offset(playedStart, y), Offset(playedEnd, y), active);
      return;
    }
    // The wave travels away from the start of the bar, and eases into the
    // line over its first and last half wavelength.
    final direction = ltr ? 1.0 : -1.0;
    const taper = _waveLength / 2;
    final path = Path()..moveTo(playedStart, y);
    for (var x = playedStart; x <= playedEnd; x += 1) {
      final edge = math.min(x - playedStart, playedEnd - x);
      final ease = edge >= taper ? 1.0 : math.sin(edge / taper * math.pi / 2);
      final angle =
          direction * (x - rect.left) / _waveLength * 2 * math.pi - phase;
      path.lineTo(x, y + amplitude * ease * math.sin(angle));
    }
    path.lineTo(playedEnd, y);
    canvas.drawPath(path, active);
  }
}
