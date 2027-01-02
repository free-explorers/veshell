import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/screen/provider/screen_slot.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/shared/widget/number_picker.dart';
import 'package:shell/shared/widget/size_reporter.dart';
import 'package:shell/status_bar/provider/status_bar_settings.dart';
import 'package:shell/status_bar/provider/status_notch_geometry.dart';
import 'package:shell/status_bar/widget/status_bar_items.dart';
import 'package:shell/status_bar/widget/status_notch_shape.dart';
import 'package:shell/theme/provider/theme.dart';

/// The status bar drawn as a notch: the system status icons and the time,
/// hung from the top of the screen in its end corner, right after the visible
/// tile picker of the workspace panel, above the workspaces.
///
/// It is as tall as the panel, and its side next to the picker is
/// rounded concentrically with the picker's end, so the notch hugs it with
/// the gap the picker keeps from the panel's edges. Its other side is flush
/// with the edge of the screen.
class StatusNotch extends ConsumerWidget {
  const StatusNotch({super.key});

  /// The gap the visible tile picker keeps from the panel's top and bottom,
  /// which the notch also keeps around the picker.
  static const double gap = (panelSize - NumberPicker.height) / 2;

  /// How far the notch reaches over the picker, above its rounded end.
  static const double pickerOverlap = NumberPicker.height / 2;

  static const double height = panelSize;

  /// The size of the icons, the tray's included.
  static const double _iconSize = 18;

  static const double _fontSize = 16;

  static const shape = StatusNotchShape(
    capRadius: NumberPicker.height / 2 + gap,
    capCenterY: gap + NumberPicker.height / 2,
    filletRadius: 24,
  );

  /// The horizontal room the curve around the picker takes before the content
  /// (whose items add their own margin).
  static const double _contentInset = NumberPicker.height / 2 + gap + 20;

  /// The room kept between the content and the edge of the screen.
  static const double _edgeInset = 12;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The notch is the slot's, whichever of its merged screens is in view.
    final screenId = ref.watch(
      mainScreenIdProvider(CurrentScreenId.of(context)),
    );
    final colors = statusBarColors(Theme.of(context));
    // The clock, last, takes the room up to the edge in its own padding.
    final showsClock = ref.watch(
      statusBarSettingsProvider.select((settings) => settings.showClock),
    );
    return SizeReporter(
      onSizeChanged: ref.read(statusNotchSizeProvider(screenId).notifier).set,
      child: ClipPath(
        // Clipped to its outline for hits too: the picker stays reachable.
        clipper: StatusNotchClipper(shape, Directionality.of(context)),
        // The notch takes the hits inside its outline (the Material absorbs
        // them), so the panel under it does not get them.
        child: Material(
          color: colors.background,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: _contentInset,
                end: showsClock ? 0 : _edgeInset,
              ),
              child: StatusBarItemTheme(
                foreground: colors.foreground,
                iconSize: _iconSize,
                fontSize: _fontSize,
                // Whole pixels: the picker before it must stay on the grid.
                child: const IntrinsicWidth(
                  stepWidth: 1,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    // The items reach the edge of the screen.
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      StatusBarIcons(),
                      // The clock sits apart from the icons.
                      StatusBarClock(
                        padding: EdgeInsetsDirectional.only(
                          start: 4,
                          end: _edgeInset,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
