import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/theme//provider/theme.dart';

class SearchInput extends StatelessWidget {
  const SearchInput({
    required this.searchController,
    required this.searchFocusNode,
    super.key,
  });

  final TextEditingController searchController;
  final FocusNode searchFocusNode;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: searchController,
      focusNode: searchFocusNode,
      autofocus: true,
      // The keyboard leaving and coming back (another screen or tile taking it
      // for a moment) must not leave the search selected, for the next key to
      // replace.
      selectAllOnFocus: false,
      // Keep the keyboard focus on the search field when the user clicks
      // anywhere else in the overview (a file row, the preview, a mode
      // button), so typing continues without an extra click. The overview
      // shortcuts no longer depend on this: they are handled above the search
      // engine.
      onTapOutside: (_) {},
      style: Theme.of(context).textTheme.titleLarge,
      decoration: InputDecoration(
        prefixIcon: const Padding(
          padding: EdgeInsets.fromLTRB(12, 12, 32, 12),
          child: ShellIcon(MdiIcons.magnify, size: 28),
        ),
        hintText: context.l10n.search,
        fillColor: Theme.of(context).colorScheme.surface,
        filled: true,
        border: const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(surfaceRadius)),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: const BorderRadius.all(Radius.circular(surfaceRadius)),
          borderSide: BorderSide(
            color: Theme.of(context).colorScheme.primary,
            width: 2,
          ),
        ),
      ),
    );
  }
}
