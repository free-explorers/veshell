import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// An option turned on or off where it is used, out of a list of settings: its
/// [icon], its [label] and a switch. Without room for the label
/// ([showsLabel]), the tooltip names it.
class LabeledSwitch extends StatelessWidget {
  const LabeledSwitch({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.value,
    required this.onChanged,
    this.showsLabel = true,
    super.key,
  });

  /// The option's, on or off: the switch alone says which.
  final IconData icon;
  final String label;

  /// Whether the label is drawn; it is told by the tooltip, and to screen
  /// readers, otherwise.
  final bool showsLabel;

  /// What it does.
  final String tooltip;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: showsLabel ? tooltip : '$label – $tooltip',
    // A click leaves it there, saying what the option does now.
    enableTapToDismiss: false,
    // One control: the label and the icon toggle it as the switch does.
    child: MergeSemantics(
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ShellIcon(
                icon,
                size: 18,
                semanticLabel: showsLabel ? null : label,
              ),
              if (showsLabel) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Switch(value: value, onChanged: onChanged),
            ],
          ),
        ),
      ),
    ),
  );
}
