import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// How tall a [SearchField] is.
enum SearchFieldSize {
  /// 48 px, as a compact field beside it: in a card, a toolbar, a list.
  medium,

  /// 56 px, in a larger text: the search a screen is for (the overview's).
  large,
}

/// A search field, the same across the shell (`docs/design/form_elements.md`):
/// a rounded pill on a tinted fill, a magnifier first, a button clearing it
/// once something is typed, and the primary color around it while focused.
class SearchField extends StatelessWidget {
  const SearchField({
    required this.controller,
    super.key,
    this.focusNode,
    this.hintText,
    this.autofocus = false,
    this.size = SearchFieldSize.medium,
    this.fillColor,
    this.selectAllOnFocus,
    this.onChanged,
    this.onSubmitted,
    this.onEditingComplete,
    this.onTap,
    this.onTapOutside,
    this.onClear,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;

  /// What is searched, `Search` by default.
  final String? hintText;
  final bool autofocus;
  final SearchFieldSize size;

  /// Its fill, one step from what it lies on: `surfaceContainerHighest` by
  /// default (on a card), the surface on a frosted panel.
  final Color? fillColor;
  final bool? selectAllOnFocus;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onEditingComplete;
  final VoidCallback? onTap;
  final TapRegionCallback? onTapOutside;

  /// Clears the search: the controller emptied (and [onChanged] told) when
  /// not given.
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isLarge = size == SearchFieldSize.large;
    const pill = BorderRadius.all(Radius.circular(100));

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => TextField(
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        selectAllOnFocus: selectAllOnFocus,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        onEditingComplete: onEditingComplete,
        onTap: onTap,
        onTapOutside: onTapOutside,
        textInputAction: TextInputAction.search,
        style: isLarge ? theme.textTheme.titleLarge : null,
        decoration: InputDecoration(
          hintText: hintText ?? context.l10n.search,
          filled: true,
          fillColor: fillColor ?? colorScheme.surfaceContainerHighest,
          contentPadding: EdgeInsetsDirectional.fromSTEB(
            0,
            isLarge ? 14 : 12,
            16,
            isLarge ? 14 : 12,
          ),
          prefixIcon: Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              isLarge ? 16 : 12,
              0,
              isLarge ? 16 : 8,
              0,
            ),
            child: ShellIcon(MdiIcons.magnify, size: isLarge ? 28 : 24),
          ),
          suffixIcon: controller.text.isEmpty
              ? null
              : Padding(
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  child: IconButton(
                    tooltip: context.l10n.clearSearch,
                    onPressed: onClear ?? _clear,
                    icon: const ShellIcon(MdiIcons.close),
                  ),
                ),
          border: const OutlineInputBorder(
            borderRadius: pill,
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: pill,
            borderSide: BorderSide(color: colorScheme.primary, width: 2),
          ),
        ),
      ),
    );
  }

  void _clear() {
    controller.clear();
    onChanged?.call('');
  }
}
