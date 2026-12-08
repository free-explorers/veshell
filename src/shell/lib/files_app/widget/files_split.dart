import 'package:flutter/gestures.dart' show DragStartBehavior;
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
    // The preview's share while the divider is dragged: kept here, so a
    // drag only lays the split out again, and given to [onChanged] once, as
    // it ends.
    final dragged = useState<double?>(null);
    // Where the drag started, and the preview's width then: the divider
    // follows the pointer's whole way from there, whatever frames it skips.
    final dragStart = useRef<(double, double)?>(null);
    final colorScheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final endWidth = previewWidth(
          width,
          dragged.value ?? fraction,
          minStartWidth: minStartWidth,
        );
        final startWidth = width - endWidth - 1;
        final dragging = dragged.value != null;
        final active = hovered.value || dragging;

        void endDrag() {
          if (dragged.value case final share?) {
            onChanged(share);
          }
          dragged.value = null;
          dragStart.value = null;
        }

        return MouseRegion(
          // The pointer may outrun the handle while it drags.
          cursor: dragging
              ? SystemMouseCursors.resizeColumn
              : MouseCursor.defer,
          child: Stack(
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
                    // From where the button went down, not past the slop.
                    dragStartBehavior: DragStartBehavior.down,
                    onHorizontalDragStart: (details) {
                      dragStart.value = (details.globalPosition.dx, endWidth);
                      dragged.value = endWidth / width;
                    },
                    onHorizontalDragUpdate: (details) {
                      final (startX, startEndWidth) = dragStart.value!;
                      final next = previewWidth(
                        width,
                        (startEndWidth - (details.globalPosition.dx - startX)) /
                            width,
                        minStartWidth: minStartWidth,
                      );
                      dragged.value = next / width;
                    },
                    onHorizontalDragEnd: (_) => endDrag(),
                    onHorizontalDragCancel: endDrag,
                    onDoubleTap: onReset,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
