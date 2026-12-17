import 'package:material_ui/material_ui.dart';

/// A form's buttons, the same across the shell
/// (`docs/design/form_elements.md`): at its end, the other actions as text
/// buttons, then its main action, filled, last; a spinner in it while the
/// action runs.
class FormActions extends StatelessWidget {
  const FormActions({
    required this.label,
    required this.onPressed,
    super.key,
    this.secondary = const [],
    this.isBusy = false,
  });

  /// The main action.
  final String label;

  /// Null while it cannot be done.
  final VoidCallback? onPressed;

  /// The other actions (Cancel, Back), [TextButton]s.
  final List<Widget> secondary;
  final bool isBusy;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.end,
    spacing: 8,
    children: [
      ...secondary,
      FilledButton(
        onPressed: isBusy ? null : onPressed,
        child: isBusy
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(label),
      ),
    ],
  );
}
