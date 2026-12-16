import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/provider/window_art.dart';

/// What every placeholder's card holds, whatever the application (see
/// `docs/specifications/application_tile.md`, "Placeholder card"):
///
/// - top right, the [actions] on the tile: its display mode, a menu, a
///   switch;
/// - in the middle, its [icon] (or its artwork) and its [title], with the
///   [input] below the title: what the tile opens on, to change;
/// - at the bottom, the [callToAction]: what a click on the card, or Enter,
///   does.
///
/// Wide, the icon sits beside the title; tall, above it.
class PlaceholderCardContent extends StatelessWidget {
  const PlaceholderCardContent({
    required this.icon,
    required this.title,
    required this.callToAction,
    this.input,
    this.actions = const [],
    this.portraitArtwork,
    this.landscapeArtwork,
    this.iconKey,
    this.titleKey,
    this.hidesMorphed = false,
    super.key,
  });

  /// Drawn in a square sized to the card.
  final Widget icon;
  final String title;

  /// Built with the widest it may grow: the room the title has.
  final Widget Function(double maxWidth)? input;
  final List<Widget> actions;
  final Widget callToAction;

  /// The application's artwork in place of its [icon]: a cover beside the
  /// title, a banner above it.
  final File? portraitArtwork;
  final File? landscapeArtwork;

  /// Put on the icon and the title, for the launcher's flying morph, which
  /// draws them itself while it plays ([hidesMorphed]).
  final Key? iconKey;
  final Key? titleKey;
  final bool hidesMorphed;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final direction = size.width > size.height
          ? Axis.horizontal
          : Axis.vertical;
      final iconSide = size.shortestSide * 6 / sqrt(size.shortestSide / 1.2);
      final artwork = direction == Axis.horizontal
          ? portraitArtwork
          : landscapeArtwork;
      final artworkAspectRatio = direction == Axis.horizontal
          ? portraitArtAspectRatio
          : landscapeArtAspectRatio;
      final artworkSize = artwork == null
          ? Size.square(iconSide)
          : direction == Axis.horizontal
          ? Size(iconSide, iconSide / artworkAspectRatio)
          : Size(iconSide * artworkAspectRatio, iconSide);
      final spacing = size.longestSide * 6 / sqrt(size.longestSide / 1.2) / 8;
      // The title and the input take at most this: a long title (a page's)
      // is cut rather than stretched across the card.
      final textMaxWidth = direction == Axis.horizontal
          ? min<double>(
              size.width - artworkSize.width - 3 * spacing,
              max(size.width * 0.4, 240),
            )
          : min<double>(size.width - 48, max(size.width * 0.6, 240));

      Widget hideMorphed(Widget child) =>
          hidesMorphed ? Opacity(opacity: 0, child: child) : child;

      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
              // The same height with or without actions: the middle stays
              // put from one application to another.
              height: 48,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                spacing: 16,
                children: actions,
              ),
            ),
          ),
          Expanded(
            flex: direction == Axis.horizontal ? 4 : 5,
            child: Padding(
              padding: direction == Axis.horizontal
                  ? EdgeInsets.symmetric(horizontal: spacing)
                  : EdgeInsets.symmetric(vertical: spacing),
              child: Flex(
                direction: direction,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: spacing,
                children: [
                  _PlaceholderArtwork(
                    key: iconKey,
                    artwork: artwork,
                    aspectRatio: artworkAspectRatio,
                    size: artworkSize,
                    icon: hideMorphed(icon),
                    hide: hidesMorphed,
                  ),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: textMaxWidth),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: direction == Axis.horizontal
                            ? CrossAxisAlignment.start
                            : CrossAxisAlignment.center,
                        children: [
                          hideMorphed(
                            Text(
                              title,
                              key: titleKey,
                              style: Theme.of(context).textTheme.displayMedium,
                              textAlign: TextAlign.center,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (input case final input?) ...[
                            const SizedBox(height: 16),
                            input(textMaxWidth),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: callToAction),
        ],
      );
    },
  );
}

/// The call to action of a placeholder's card, in words: the primary color
/// while the tile has the keyboard.
class PlaceholderCallToAction extends StatelessWidget {
  const PlaceholderCallToAction({
    required this.label,
    required this.isFocused,
    super.key,
  });

  final String label;
  final bool isFocused;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: theme.textTheme.headlineSmall!.copyWith(
          color: isFocused ? theme.colorScheme.primary : theme.disabledColor,
        ),
      ),
    );
  }
}

/// The input of a placeholder's card: what the tile opens on, as a pill.
/// A click makes it a field; Enter (or the check, or a click outside) submits
/// what was typed, Escape gives the [text] back.
///
/// [onSubmitted] says whether it took the text: the field stays open on one
/// it refused (a folder that is not there), in the error color.
class PlaceholderInput extends HookWidget {
  const PlaceholderInput({
    required this.text,
    required this.onSubmitted,
    required this.maxWidth,
    this.icon,
    this.hint,
    this.trailing = const [],
    this.keyboardType,
    this.submitsOnTapOutside = true,
    super.key,
  });

  final String text;

  /// Before the text, saying what it is, unless the card already does (a
  /// folder under Files).
  final IconData? icon;
  final bool Function(String text) onSubmitted;
  final double maxWidth;

  /// Shown, muted, while [text] is empty (a page with no address yet).
  final String? hint;

  /// Beside the pill: undoing it, forgetting it.
  final List<Widget> trailing;
  final TextInputType? keyboardType;

  /// Whether a click outside submits the edit, else gives the [text] back:
  /// an address opens its page when submitted, which a click elsewhere
  /// should not do.
  final bool submitsOnTapOutside;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final editing = useState(false);
    final refused = useState(false);
    final controller = useTextEditingController(text: text);
    final focusNode = useFocusNode(skipTraversal: true);
    // Outlined in the primary color while it has the keyboard.
    useListenable(focusNode);

    useEffect(() {
      if (!editing.value) {
        controller.text = text;
      }
      return null;
    }, [text]);

    void close() {
      editing.value = false;
      refused.value = false;
      focusNode.unfocus();
    }

    void submit() {
      if (!editing.value) {
        return;
      }
      if (controller.text == text || onSubmitted(controller.text)) {
        close();
      } else {
        refused.value = true;
      }
    }

    void cancel() {
      controller.text = text;
      close();
    }

    final muted = theme.disabledColor;
    final textStyle = theme.textTheme.bodyLarge;

    // One layout open or not, so nothing moves as it opens: the icon, the
    // text, then the pencil (the check while it is open), each with the same
    // room around it.
    final Widget content;
    if (editing.value) {
      content = IntrinsicWidth(
        // Enter and Escape are the field's, not the card's (Enter would open
        // the tile).
        child: Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.enter):
                DoNothingAndStopPropagationTextIntent(),
            SingleActivator(LogicalKeyboardKey.numpadEnter):
                DoNothingAndStopPropagationTextIntent(),
          },
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): cancel,
            },
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              autocorrect: false,
              keyboardType: keyboardType,
              style: textStyle?.copyWith(
                color: refused.value ? theme.colorScheme.error : null,
              ),
              onChanged: (_) => refused.value = false,
              onSubmitted: (_) => submit(),
              // The field keeps the keyboard on a text it refused; [submit]
              // lets it go otherwise.
              onEditingComplete: () {},
              // A click elsewhere (on the call to action, typically) keeps
              // the edit: otherwise the field would still show it while the
              // tile opens on the old text. One it refuses is given back.
              onTapOutside: (_) {
                if (!editing.value) {
                  return;
                }
                if (submitsOnTapOutside) {
                  submit();
                }
                if (editing.value) {
                  cancel();
                }
              },
              decoration: InputDecoration(
                isDense: true,
                // Set in the card's line.
                filled: false,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: hint,
              ),
            ),
          ),
        ),
      );
    } else {
      // Not a disabled field: its intrinsic width falls short of the text it
      // shows.
      content = Text(
        text.isEmpty ? hint ?? '' : text,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: textStyle?.copyWith(color: muted),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Material(
            clipBehavior: Clip.antiAlias,
            color: Colors.white.withAlpha(12),
            shape: StadiumBorder(
              side: focusNode.hasFocus
                  ? BorderSide(color: theme.colorScheme.primary, width: 2)
                  : BorderSide.none,
            ),
            child: InkWell(
              mouseCursor: editing.value
                  ? SystemMouseCursors.text
                  : WidgetStateMouseCursor.clickable,
              onTap: editing.value
                  ? null
                  : () {
                      controller
                        ..text = text
                        ..selection = TextSelection.collapsed(
                          offset: text.length,
                        );
                      editing.value = true;
                      // Not `autofocus`: the card holds the keyboard, which
                      // it would leave there.
                      WidgetsBinding.instance.addPostFrameCallback(
                        (_) => focusNode.requestFocus(),
                      );
                    },
              child: SizedBox(
                height: 48,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 8,
                    children: [
                      if (icon case final icon?)
                        ShellIcon(icon, size: 20, color: muted),
                      // Within the room it has, else cut.
                      Flexible(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: max(maxWidth - 96, 120),
                          ),
                          child: content,
                        ),
                      ),
                      // Part of the field: a press on it is not a click
                      // outside, which would close the field under it and let
                      // the pill take the release and open it again.
                      TextFieldTapRegion(
                        child: SizedBox.square(
                          dimension: 40,
                          child: editing.value
                              ? IconButton(
                                  tooltip: MaterialLocalizations.of(
                                    context,
                                  ).okButtonLabel,
                                  padding: EdgeInsets.zero,
                                  onPressed: submit,
                                  icon: const ShellIcon(
                                    MdiIcons.check,
                                    size: 20,
                                  ),
                                )
                              : Center(
                                  child: ShellIcon(
                                    MdiIcons.pencil,
                                    size: 20,
                                    color: muted,
                                  ),
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        for (final widget in trailing)
          Padding(padding: const EdgeInsets.only(left: 8), child: widget),
      ],
    );
  }
}

/// The application's artwork in place of its icon, when it has one, at
/// [size], clamped to the room the card leaves; its [icon] otherwise.
class _PlaceholderArtwork extends StatelessWidget {
  const _PlaceholderArtwork({
    required this.artwork,
    required this.aspectRatio,
    required this.size,
    required this.icon,
    required this.hide,
    super.key,
  });

  final File? artwork;
  final double aspectRatio;
  final Size size;

  /// Shown without artwork, or when it fails to load.
  final Widget icon;

  /// Whether the opening morph paints the icon itself.
  final bool hide;

  @override
  Widget build(BuildContext context) {
    final image = artwork;
    if (image == null) {
      return SizedBox.fromSize(size: size, child: icon);
    }
    // The box is clamped to the card's room; the artwork keeps its ratio
    // inside it.
    return SizedBox.fromSize(
      size: size,
      child: Center(
        child: AspectRatio(
          aspectRatio: aspectRatio,
          child: Opacity(
            opacity: hide ? 0 : 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(size.shortestSide * 0.06),
              child: Image.file(
                image,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => icon,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
