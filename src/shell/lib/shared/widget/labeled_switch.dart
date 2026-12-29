import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// An option turned on or off where it is used, out of a list of settings: its
/// [icon], its [label] and a switch.
class LabeledSwitch extends StatelessWidget {
  const LabeledSwitch({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// The option's, on or off: the switch alone says which.
  final IconData icon;
  final String label;

  /// What it does.
  final String tooltip;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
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
              ShellIcon(icon, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Switch(value: value, onChanged: onChanged),
            ],
          ),
        ),
      ),
    ),
  );
}
