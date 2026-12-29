import 'package:material_ui/material_ui.dart';

/// The size of every icon a tab's buttons show: its own (close, display
/// mode) and its application's (Web's navigation, a login's key).
const tabIconSize = 16.0;

/// The pill a tab is drawn on where no bar holds it: the overview's content
/// panel, and a tile's dialog area. Only the selected one is tinted.
class TabPill extends StatelessWidget {
  const TabPill({required this.isSelected, required this.child, super.key});

  final bool isSelected;
  final Widget child;

  /// The color of what a pill shows.
  static Color foreground(ThemeData theme, {required bool isSelected}) =>
      isSelected
      ? theme.colorScheme.onPrimaryContainer
      : theme.colorScheme.onSurface;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      borderRadius: BorderRadius.circular(24),
      color: isSelected
          ? theme.colorScheme.primaryContainer
          : theme.colorScheme.surfaceContainerLow,
      textStyle: theme.textTheme.labelLarge?.copyWith(
        color: foreground(theme, isSelected: isSelected),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// A pill-shaped tab of a content panel: an icon, a label and an optional
/// trailing action. Only the selected tab is tinted, and the foreground is
/// handed to [trailingBuilder] so the trailing action matches.
///
/// Kept free of feature imports: the caller supplies the icon and (localized)
/// label.
class PanelTab extends StatelessWidget {
  const PanelTab({
    required this.icon,
    required this.label,
    required this.isSelected,
    this.onTap,
    this.trailingBuilder,
    super.key,
  });

  final Widget icon;
  final String label;
  final bool isSelected;
  final VoidCallback? onTap;
  final Widget Function(Color foregroundColor)? trailingBuilder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foregroundColor = TabPill.foreground(theme, isSelected: isSelected);

    return TabPill(
      isSelected: isSelected,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(dimension: 32, child: icon),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge,
                ),
              ),
              if (trailingBuilder != null) ...[
                const SizedBox(width: 4),
                trailingBuilder!(foregroundColor),
              ],
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }
}
