import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// A large play/pause button: a rounded square while playing, a circle while
/// paused, morphing between the two. Disabled while [onPressed] is null.
class PlayPauseButton extends StatelessWidget {
  const PlayPauseButton({
    required this.isPlaying,
    required this.onPressed,
    required this.size,
    required this.iconSize,
    required this.playingRadius,
    super.key,
  });

  final bool isPlaying;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;

  /// The corners' radius while playing.
  final double playingRadius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    return Tooltip(
      message: isPlaying ? context.l10n.pause : context.l10n.play,
      child: Material(
        color: enabled
            ? scheme.primary
            : scheme.onSurface.withValues(alpha: 0.12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            isPlaying ? playingRadius : size / 2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        animationDuration: const Duration(milliseconds: 250),
        child: InkWell(
          onTap: onPressed,
          child: SizedBox.square(
            dimension: size,
            child: Center(
              child: ShellIcon(
                isPlaying ? MdiIcons.pause : MdiIcons.play,
                size: iconSize,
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
