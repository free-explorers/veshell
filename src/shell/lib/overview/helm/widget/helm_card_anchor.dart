import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/overview/model/helm_card.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/frosted_surface.dart';
import 'package:shell/theme/provider/theme.dart';

/// How long the outline of a revealed card takes to fade.
const _highlightDuration = Duration(milliseconds: 1200);

/// Where the Helm opens when it is asked to reveal [card]: scrolls [child]
/// into view, then runs [onReveal], or by default outlines it for a moment.
class HelmCardAnchor extends HookConsumerWidget {
  const HelmCardAnchor({
    required this.card,
    required this.child,
    this.onReveal,
    super.key,
  });

  final HelmCard card;
  final Widget child;

  /// Returns whether it took care of showing the card, which is outlined
  /// otherwise.
  final bool Function()? onReveal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenId = CurrentScreenId.maybeOf(context);
    final isRequested =
        screenId != null &&
        ref.watch(
          overviewStateProvider(
            screenId,
          ).select((state) => state.revealedCard == card),
        );
    final highlight = useAnimationController(
      duration: _highlightDuration,
      initialValue: 1,
    );
    useEffect(() {
      if (!isRequested) return null;
      // Once the overview has appeared: by then the cards whose state is read
      // on the bus have come in, and moved the others.
      final timer = Timer(frostDuration, () async {
        if (!context.mounted) return;
        final provider = overviewStateProvider(screenId);
        // Another anchor of the card answered first.
        if (ref.read(provider).revealedCard != card) return;
        ref.read(provider.notifier).cardRevealed();
        await Scrollable.ensureVisible(
          context,
          alignment: 0.5,
          duration: Durations.short4,
          curve: Curves.easeInOut,
        );
        if (!context.mounted) return;
        if (onReveal?.call() ?? false) return;
        highlight.forward(from: 0);
      });
      return timer.cancel;
    }, [isRequested]);
    return AnimatedBuilder(
      animation: highlight,
      builder: (context, child) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: highlight.isAnimating
            ? BoxDecoration(
                borderRadius: BorderRadius.circular(surfaceRadius),
                border: Border.all(
                  width: 2,
                  color: Theme.of(context).colorScheme.primary.withValues(
                    alpha: 1 - Curves.easeIn.transform(highlight.value),
                  ),
                ),
              )
            : const BoxDecoration(),
        child: child,
      ),
      child: child,
    );
  }
}
