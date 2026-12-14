import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// A question over a tile's content, which waits for its answer behind a
/// scrim: what a window of the client would be for another application.
class TileQuestion extends StatelessWidget {
  const TileQuestion({
    required this.title,
    required this.actions,
    required this.onCancel,
    this.content,
    this.focusScopeNode,
    super.key,
  });

  final String title;

  /// Under the title.
  final Widget? content;

  /// The buttons, the one to expect last.
  final List<Widget> actions;

  /// The keyboard's place in the question, for its owner to move there.
  final FocusScopeNode? focusScopeNode;

  /// Escape.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.scrim.withValues(alpha: 0.32),
      child: Center(
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): onCancel,
          },
          child: FocusScope(
            node: focusScopeNode,
            child: TileQuestionCard(
              title: title,
              content: content,
              actions: actions,
            ),
          ),
        ),
      ),
    );
  }
}

/// The card of a [TileQuestion], alone for a question the tile does not wait
/// for.
class TileQuestionCard extends StatelessWidget {
  const TileQuestionCard({
    required this.title,
    required this.actions,
    this.content,
    super.key,
  });

  final String title;
  final Widget? content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Material(
        elevation: 6,
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 408),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleLarge),
                if (content case final content?) ...[
                  const SizedBox(height: 16),
                  DefaultTextStyle.merge(
                    style: theme.textTheme.bodyMedium,
                    child: content,
                  ),
                ],
                const SizedBox(height: 24),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: actions,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
