import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// A password field, the same across the shell
/// (`docs/design/form_elements.md`): a text field of the theme, hidden, with
/// the button showing it last, after its [actions] (generating one, say).
class PasswordField extends HookWidget {
  const PasswordField({
    required this.controller,
    super.key,
    this.labelText,
    this.hintText,
    this.helperText,
    this.errorText,
    this.focusNode,
    this.autofocus = false,
    this.readOnly = false,
    this.enabled,
    this.isObscured,
    this.actions = const [],
    this.style,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String? labelText;
  final String? hintText;
  final String? helperText;
  final String? errorText;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool readOnly;
  final bool? enabled;

  /// Whether it is hidden, when several fields show or hide together (a
  /// password typed twice); its own otherwise.
  final ValueNotifier<bool>? isObscured;

  /// Buttons before the one showing it.
  final List<Widget> actions;
  final TextStyle? style;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final own = useValueNotifier(true);
    final isObscured = this.isObscured ?? own;
    useListenable(isObscured);
    // Tab goes from the field to the next one, not through the eye.
    final toggleFocus = useFocusNode(skipTraversal: true);
    final toggle = IconButton(
      focusNode: toggleFocus,
      tooltip: isObscured.value ? l10n.showPassword : l10n.hidePassword,
      icon: ShellIcon(isObscured.value ? MdiIcons.eye : MdiIcons.eyeOff),
      onPressed: () => isObscured.value = !isObscured.value,
    );

    return TextField(
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      readOnly: readOnly,
      enabled: enabled,
      obscureText: isObscured.value,
      enableSuggestions: false,
      autocorrect: false,
      style: style,
      textInputAction: textInputAction,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        labelText: labelText,
        hintText: hintText,
        helperText: helperText,
        helperMaxLines: 3,
        errorText: errorText,
        suffixIcon: actions.isEmpty
            ? toggle
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [...actions, toggle],
              ),
      ),
    );
  }
}
