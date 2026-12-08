import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';

/// The preview's share of a Files tile's width until its divider is dragged.
const filesDefaultPreviewFraction = 0.5;

/// The narrowest a preview gets.
const filesPreviewMinWidth = 280.0;

/// How wide the divider takes a drag: wider than it is drawn.
const _handleWidth = 9.0;

/// The lists ([start]) beside the preview ([end]), split by a divider that
/// drags: [fraction] is the preview's share of the width, kept so each side
/// keeps at least [minStartWidth] and [filesPreviewMinWidth]. A drag reports
/// the new share to [onChanged], a double click goes back to the default
/// ([onReset]).
class FilesSplit extends HookWidget {
  const FilesSplit({
    required this.start,
    required this.end,
    required this.fraction,
    required this.minStartWidth,
    required this.onChanged,
    required this.onReset,
    super.key,
  });

  final Widget start;
  final Widget end;
  final double? fraction;
  final double minStartWidth;
  final ValueChanged<double> onChanged;
  final VoidCallback onReset;

  /// The preview's width in [width], its share [fraction] kept between the
  /// two sides' least widths (shared out when the tile is too narrow for
  /// both).
  static double previewWidth(
    double width,
    double? fraction, {
    required double minStartWidth,
  }) {
    final wanted = width * (fraction ?? filesDefaultPreviewFraction);
    if (width < minStartWidth + filesPreviewMinWidth) {
      return width *
          filesPreviewMinWidth /
          (minStartWidth + filesPreviewMinWidth);
    }
    return wanted.clamp(filesPreviewMinWidth, width - minStartWidth);
  }

  @override
  Widget build(BuildContext context) {
    final hovered = useState(false);
    final dragging = useState(false);
    final colorScheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final endWidth = previewWidth(
          width,
          fraction,
          minStartWidth: minStartWidth,
        );
        final startWidth = width - endWidth - 1;
        final active = hovered.value || dragging.value;
        return Stack(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: startWidth, child: start),
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: active ? colorScheme.primary : null,
                ),
                Expanded(child: end),
              ],
            ),
            Positioned(
              left: startWidth + 0.5 - _handleWidth / 2,
              width: _handleWidth,
              top: 0,
              bottom: 0,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                onEnter: (_) => hovered.value = true,
                onExit: (_) => hovered.value = false,
                child: GestureDetector(
                  key: const ValueKey('files-split-handle'),
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: (_) => dragging.value = true,
                  onHorizontalDragUpdate: (details) {
                    final next = previewWidth(
                      width,
                      (endWidth - details.delta.dx) / width,
                      minStartWidth: minStartWidth,
                    );
                    onChanged(next / width);
                  },
                  onHorizontalDragEnd: (_) => dragging.value = false,
                  onHorizontalDragCancel: () => dragging.value = false,
                  onDoubleTap: onReset,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
