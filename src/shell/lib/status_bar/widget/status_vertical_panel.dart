import 'package:material_ui/material_ui.dart';
import 'package:shell/status_bar/widget/status_bar_items.dart';

/// The status bar drawn as the bottom of the screen panel: the system status
/// icons, then the time, one below the other. It has the background and the
/// colours of the panel, which it is a part of.
///
/// When it is given less height than it needs, it scrolls, its end in view.
class StatusVerticalPanel extends StatelessWidget {
  const StatusVerticalPanel({super.key});

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
    behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
    child: SingleChildScrollView(
      reverse: true,
      child: StatusBarItemTheme(
        // The colour of the panel's own buttons.
        foreground: Theme.of(context).colorScheme.onSurfaceVariant,
        iconSize: 20,
        fontSize: 12,
        axis: Axis.vertical,
        child: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            StatusBarIcons(),
            // The clock sits apart from the icons and from the screen menu.
            StatusBarClock(
              padding: EdgeInsetsDirectional.symmetric(vertical: 4),
            ),
          ],
        ),
      ),
    ),
  );
}
