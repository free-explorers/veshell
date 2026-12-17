import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/widget/form/search_field.dart';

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
    return SearchField(
      controller: searchController,
      focusNode: searchFocusNode,
      autofocus: true,
      size: SearchFieldSize.large,
      fillColor: Theme.of(context).colorScheme.surface,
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
    );
  }
}
