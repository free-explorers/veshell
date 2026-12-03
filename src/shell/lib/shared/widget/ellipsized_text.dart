import 'package:flutter/rendering.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';

/// One line of [text], ending in an ellipsis when it does not fit, placed by
/// [builder] in an area that shows the whole of it in a tooltip on hover once
/// it has been cut.
///
/// Whether the text was cut is read from its laid out paragraph when the
/// pointer enters the area, rather than with a [LayoutBuilder]: this text may
/// sit in a row whose width is measured from its intrinsic width, which a
/// [LayoutBuilder] cannot give.
class EllipsizedText extends HookWidget {
  const EllipsizedText(
    this.text, {
    super.key,
    this.style,
    this.builder = _textAlone,
  });

  /// How long the pointer rests on the area before the tooltip shows, so
  /// that passing over it on the way elsewhere shows nothing.
  static const hoverDelay = Duration(milliseconds: 500);

  final String text;
  final TextStyle? style;

  /// Builds the hovered area around the text: the text alone by default.
  final Widget Function(BuildContext context, Widget text) builder;

  static Widget _textAlone(BuildContext context, Widget text) => text;

  @override
  Widget build(BuildContext context) {
    // Global keys keep the area, and the paragraph in it, when the tooltip
    // comes and goes around them: the area's state (an icon, its buttons)
    // survives.
    final areaKey = useMemoized(GlobalKey.new);
    final textKey = useMemoized(GlobalKey.new);
    final isCut = useState(false);

    void measure() {
      final paragraph = textKey.currentContext?.findRenderObject();
      isCut.value =
          paragraph is RenderParagraph &&
          paragraph.hasSize &&
          paragraph.didExceedMaxLines;
    }

    final label = Text(
      text,
      key: textKey,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return MouseRegion(
      onEnter: (_) => measure(),
      child: Tooltip(
        message: isCut.value ? text : '',
        waitDuration: hoverDelay,
        child: KeyedSubtree(key: areaKey, child: builder(context, label)),
      ),
    );
  }
}
