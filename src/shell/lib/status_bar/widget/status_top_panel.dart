import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/status_bar/provider/status_bar_settings.dart';
import 'package:shell/status_bar/widget/status_bar_items.dart';

/// The status bar drawn as a thin panel across the top of the workspaces,
/// like a tablet's: the system status icons, then the time, at its end. The
/// workspaces are laid out below it.
class StatusTopPanel extends ConsumerWidget {
  const StatusTopPanel({super.key});

  static const double height = 28;

  static const double _edgeInset = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = statusBarColors(Theme.of(context));
    // The clock, last, takes the room up to the edge in its own padding.
    final showsClock = ref.watch(
      statusBarSettingsProvider.select((settings) => settings.showClock),
    );
    return Material(
      color: colors.background,
      child: SizedBox(
        height: height,
        child: Padding(
          // The items add their own margin.
          padding: EdgeInsetsDirectional.only(
            start: _edgeInset,
            end: showsClock ? 0 : _edgeInset,
          ),
          child: StatusBarItemTheme(
            foreground: colors.foreground,
            child: const Row(
              // The items reach the edge of the screen.
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Spacer(),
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
    );
  }
}
