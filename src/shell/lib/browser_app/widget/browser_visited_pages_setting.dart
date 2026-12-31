import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/l10n/l10n.dart';

/// The setting clearing the pages visited in Web: nothing to choose, only
/// to forget.
class BrowserVisitedPagesSetting extends ConsumerWidget {
  const BrowserVisitedPagesSetting({
    required this.title,
    required this.description,
    super.key,
  });

  final String title;
  final String description;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasPages = ref.watch(
      browserVisitedPagesStateProvider.select(
        (visited) => visited.pages.isNotEmpty,
      ),
    );
    return ListTile(
      title: Text(title),
      subtitle: Text(description),
      trailing: FilledButton.tonal(
        onPressed: hasPages
            ? ref.read(browserVisitedPagesStateProvider.notifier).clear
            : null,
        child: Text(context.l10n.clearAll),
      ),
    );
  }
}
