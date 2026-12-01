import 'package:material_ui/material_ui.dart';
import 'package:shell/shared/widget/expandable_container.dart';

/// A row of a card that opens as a card of its own over the row, leaving the
/// rest of its card where it is: [ExpandableContainer.of] opens and closes
/// it.
///
/// Closed, the row is part of its card (transparent, square). Open, it is a
/// raised card on the card's own tone (`surfaceContainerLow`), standing out
/// by its elevation; what it opens on (a list) sits a shade lighter, on
/// `surfaceContainer`.
///
/// The opened card's height is bounded by the screen: a list under the row
/// is a `Flexible` direct child of the column [builder] returns.
class ExpandableRow extends StatelessWidget {
  const ExpandableRow({required this.builder, super.key});

  final Widget Function(BuildContext context, {required bool isExpanded})
  builder;

  @override
  Widget build(BuildContext context) {
    return ExpandableContainer(
      builder: (context, {required isExpanded}) => Card(
        margin: EdgeInsets.zero,
        elevation: isExpanded ? 3 : 0,
        color: isExpanded
            ? Theme.of(context).colorScheme.surfaceContainerLow
            : Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(isExpanded ? 12 : 0),
        ),
        clipBehavior: Clip.antiAlias,
        child: builder(context, isExpanded: isExpanded),
      ),
    );
  }
}
