import 'dart:math';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/overview/widget/overview_content.dart';
import 'package:shell/overview/widget/overview_shortcuts.dart';
import 'package:shell/overview/widget/search/search_engine.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/clock.dart';
import 'package:shell/shared/widget/frosted_surface.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/theme//provider/theme.dart';

/// Minimum width the search engine is allowed to shrink to.
const _minSearchEngineWidth = 524.0;

/// Gap between the search engine and the overview content.
const _overviewGap = 16.0;

/// Flex weights keeping the search engine / overview content split at 2:5.
const _searchEngineFlex = 2;
const _overviewContentFlex = 5;

/// The overview overlay: search, clock and content panes.
///
/// The rest of the screen behind it is blurred by `OverviewBlurTarget`; this
/// widget only fades the overlay in and lays the translucent white wash over
/// the blurred layer.
class OverviewWidget extends HookConsumerWidget {
  const OverviewWidget({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenId = CurrentScreenId.of(context);

    final isDisplayed = ref.watch(
      overviewStateProvider(screenId).select((state) => state.isDisplayed),
    );

    // Same duration as `OverviewBlurTarget`, so the wash and the blur it sits
    // on stay in step.
    final animationController = useAnimationController(duration: frostDuration);

    // Drive the overlay from the current value, not only from changes, so it
    // stays in step with `OverviewBlurTarget` (which uses the same watch
    // recipe). `ref.listen` alone never fires for a value that is already set
    // when the widget mounts, so a subtree recreated while the overview is
    // displayed (e.g. a monitor reconnecting across a suspend) would leave the
    // screen blurred by the blur target with no overlay to see or close.
    useEffect(() {
      if (isDisplayed) {
        animationController.forward();
      } else {
        animationController.reverse();
      }
      return null;
    }, [isDisplayed]);

    // Matching that: a subtree mounted while the overview is displayed comes up
    // fully present instead of fading in over a screen that is already blurred.
    final settled = useRef(false);
    if (!settled.value) {
      settled.value = true;
      animationController.value = isDisplayed ? 1 : 0;
    }

    return AnimatedBuilder(
      animation: animationController,
      builder: (context, child) {
        if (animationController.value > 0.0) {
          return _OverviewScrim(
            animationController: animationController,
            child: child,
          );
        }
        return const SizedBox.shrink();
      },
      child: HookConsumer(
        builder: (context, ref, child) {
          final focusScopeNode = useFocusScopeNode(
            debugLabel: 'OverviewFocusNode',
          );
          return OverviewShortcuts(
            child: FocusScope(
              node: focusScopeNode,
              autofocus: true,
              child: Stack(
                alignment: Alignment.topCenter,
                children: [
                  // The whole background between the panes closes the
                  // overview, like clicking outside a dialog. The panes sit
                  // above it and keep their own clicks.
                  Positioned.fill(
                    child: Material(
                      type: MaterialType.transparency,
                      // The default ripple starts at a third of its final
                      // size, here a third of the screen; the splash grows
                      // from the click.
                      child: InkWell(
                        splashFactory: InkSplash.splashFactory,
                        onTap: () => ref
                            .read(overviewStateProvider(screenId).notifier)
                            .toggle(),
                      ),
                    ),
                  ),
                  // Only a hint that the background closes the overview.
                  const Positioned(
                    top: 0,
                    left: 0,
                    child: IgnorePointer(
                      child: SizedBox.square(
                        dimension: panelSize,
                        child: Center(child: ShellIcon(MdiIcons.close)),
                      ),
                    ),
                  ),
                  const Positioned(
                    top: 12,
                    child: IgnorePointer(child: ClockWidget()),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(
                      left: 64,
                      right: 64,
                      bottom: 64,
                      top: 96,
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final availableWidth = max<double>(
                          0,
                          constraints.maxWidth - _overviewGap,
                        );
                        // Snap the split to whole logical pixels. The content
                        // pane hosts live Wayland surfaces, and a fractional
                        // origin makes Flutter sample their external textures
                        // bilinearly (an "always blurry" window), while the
                        // workspace tiles land on whole pixels.
                        final searchWidth = min(
                          max(
                            _minSearchEngineWidth,
                            availableWidth *
                                _searchEngineFlex /
                                (_searchEngineFlex + _overviewContentFlex),
                          ),
                          availableWidth,
                        ).roundToDouble();
                        return Row(
                          children: [
                            SizedBox(
                              width: searchWidth,
                              child: const _Pane(child: SearchEngine()),
                            ),
                            const SizedBox(width: _overviewGap),
                            const Expanded(
                              child: _Pane(child: OverviewContentPane()),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The translucent wash drawn over the blurred layer while the overview is
/// open, plus the fade of the overview content itself.
///
/// This used to be an `AnimatedBlurBackground` wrapping the whole overview in a
/// `BackdropFilter`; the blur now lives on the rest of the screen
/// (`OverviewBlurTarget`), so this only frosts (tint + grain) and fades.
class _OverviewScrim extends HookWidget {
  const _OverviewScrim({required this.animationController, this.child});

  final Widget? child;
  final AnimationController animationController;

  @override
  Widget build(BuildContext context) {
    // Mirror the old tint curve: it derived the white-wash alpha from the
    // animated blur sigma (0..16), so keep the same 0..16*255/100 ramp.
    //
    // The two `Interval`s are a deliberate stagger, not dead time: the wash
    // comes first on the way in and leaves last on the way out, with the panes
    // opposite it. Each interval's clamped end sits behind the other layer's
    // motion, so neither is visible as a hold — unlike the dialog backdrop,
    // which has nothing else animating over it and therefore runs its frost
    // ramp unstretched (see `frostDuration`).
    final tintAnimation = useMemoized(
      () => Tween<double>(begin: 0, end: 1).animate(
        CurvedAnimation(
          parent: animationController,
          curve: const Interval(0, 0.6, curve: Curves.easeInOut),
        ),
      ),
      [animationController],
    );

    final opacityAnimation = useMemoized(
      () => Tween<double>(begin: 0, end: 1).animate(
        CurvedAnimation(
          parent: animationController,
          curve: const Interval(0.4, 1, curve: Curves.easeInOut),
        ),
      ),
      [animationController],
    );

    return FrostedSurface(
      // The overview background: a bright, theme-hued wash over the blurred
      // screen. It must absorb the clicks that fall between the panes, or they
      // reach the desktop behind the overview.
      tint: frostedGlassTint(
        Theme.of(context).colorScheme,
      ).withAlpha((frostedWashAlpha * tintAnimation.value).round()),
      frame: false,
      highlight: false,
      absorbPointers: true,
      child: Opacity(opacity: opacityAnimation.value, child: child),
    );
  }
}

/// One of the overview's panes: a click on its empty parts stays in the pane
/// instead of falling through to the background, which closes the overview.
class _Pane extends StatelessWidget {
  const _Pane({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Listener(behavior: HitTestBehavior.opaque, child: child);
  }
}
