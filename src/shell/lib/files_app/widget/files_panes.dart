import 'package:material_ui/material_ui.dart';
import 'package:shell/files_app/model/files_navigation.dart';

/// How long the panes take to slide to the next folder.
const filesSlideDuration = Duration(milliseconds: 220);

/// Slides [child] in and out when [path] changes: deeper folders come in from
/// the right, shallower ones from the left, and a folder at the same depth (a
/// sibling) replaces it in place.
class FilesSlidingPanes extends StatelessWidget {
  const FilesSlidingPanes({
    required this.path,
    required this.direction,
    required this.animate,
    required this.child,
    super.key,
  });

  final String path;
  final FilesNavigationDirection direction;
  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final key = ValueKey(path);
    final sign = switch (direction) {
      FilesNavigationDirection.forward => 1.0,
      FilesNavigationDirection.backward => -1.0,
      FilesNavigationDirection.none => 0.0,
    };
    return ClipRect(
      child: AnimatedSwitcher(
        // Always the same: a pane keeps the duration it came in with for its
        // way out, so a pane shown without a slide (the first one, a sibling)
        // would otherwise vanish at once when the next folder slides in.
        duration: animate ? filesSlideDuration : Duration.zero,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (current, previous) =>
            Stack(fit: StackFit.expand, children: [...previous, ?current]),
        // A new closure on every build: the switcher then rebuilds the
        // outgoing pane's transition too, so it leaves in the direction of
        // this navigation rather than the one it came in with.
        transitionBuilder: (pane, animation) {
          final incoming = pane.key == key;
          if (sign == 0) {
            // Same depth: the contents change in place, nothing slides.
            return incoming ? pane : const SizedBox.shrink();
          }
          final begin = Offset(incoming ? sign * 0.35 : -sign * 0.35, 0);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween(
                begin: begin,
                end: Offset.zero,
              ).animate(animation),
              child: pane,
            ),
          );
        },
        child: KeyedSubtree(key: key, child: child),
      ),
    );
  }
}

/// The narrow layout's preview: full-tile, sliding in over the list.
class FilesPreviewSheet extends StatelessWidget {
  const FilesPreviewSheet({
    required this.open,
    required this.animate,
    required this.child,
    super.key,
  });

  final bool open;
  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !open,
      child: AnimatedSlide(
        offset: open ? Offset.zero : const Offset(1, 0),
        duration: animate ? filesSlideDuration : Duration.zero,
        curve: Curves.easeOutCubic,
        child: AnimatedOpacity(
          opacity: open ? 1 : 0,
          duration: animate ? filesSlideDuration : Duration.zero,
          child: Material(
            color: Theme.of(context).colorScheme.surface,
            child: child,
          ),
        ),
      ),
    );
  }
}
