import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/browser_app/widget/search_engine_menu.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/launcher/model/launcher_search.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/app_drawer/app_grid.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launch_morph.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launcher_item_icon.dart';

/// What the launcher's search offers, below its field: one list, the entry
/// searching in Web last (see
/// `docs/specifications/application_launcher.md`).
class LauncherResults extends StatelessWidget {
  const LauncherResults({
    required this.results,
    required this.query,
    required this.selectedIndex,
    required this.origins,
    required this.onLaunch,
    required this.onEngineMenuClosed,
    super.key,
  });

  final List<LauncherItem> results;

  /// The search, whose matches are emphasized.
  final String query;

  /// The one `Enter` opens.
  final int selectedIndex;

  /// Each result records here how to find where it sits, for the opening
  /// morph of one opened by the keyboard.
  final Map<int, LaunchOriginGetter> origins;

  final void Function(LauncherItem item, LaunchOrigin? origin) onLaunch;

  /// The search engine's menu gives the keyboard back.
  final VoidCallback onEngineMenuClosed;

  @override
  Widget build(BuildContext context) => TextFieldTapRegion(
    child: Material(
      elevation: 3,
      color: Theme.of(context).colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (index, item) in results.indexed)
              LauncherResult(
                key: ValueKey(item.id),
                item: item,
                query: query,
                isSelected: index == selectedIndex,
                onOrigin: (origin) => origins[index] = origin,
                onLaunch: (origin) => onLaunch(item, origin),
                onEngineMenuClosed: onEngineMenuClosed,
              ),
          ],
        ),
      ),
    ),
  );
}

/// One result: its icon, its name, and what it is or where it leads.
class LauncherResult extends HookConsumerWidget {
  const LauncherResult({
    required this.item,
    required this.query,
    required this.isSelected,
    required this.onOrigin,
    required this.onLaunch,
    required this.onEngineMenuClosed,
    super.key,
  });

  final LauncherItem item;
  final String query;
  final bool isSelected;

  /// Given, as it is built, how to find where it sits.
  final ValueChanged<LaunchOriginGetter> onOrigin;
  final ValueChanged<LaunchOrigin?> onLaunch;
  final VoidCallback onEngineMenuClosed;

  static const _iconSize = 36.0;
  static final BorderRadius _radius = BorderRadius.circular(16);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final iconKey = useMemoized(GlobalKey.new);
    final labelKey = useMemoized(GlobalKey.new);
    LaunchOrigin? origin() => launchOriginOf(
      item: context,
      icon: iconKey.currentContext,
      label: labelKey.currentContext,
    );
    onOrigin(origin);

    useEffect(() {
      if (isSelected) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            context.findRenderObject()?.showOnScreen();
          }
        });
      }
      return null;
    }, [isSelected]);

    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final secondary = theme.textTheme.bodyMedium?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );
    final item = this.item;
    final (InlineSpan title, InlineSpan detail) = switch (item) {
      LauncherAddress(:final name) => (
        TextSpan(text: l10n.launcherOpenAddress(name)),
        TextSpan(text: l10n.launcherWebAddress),
      ),
      LauncherWebSearch(:final query, :final engine) => (
        TextSpan(text: l10n.launcherSearchInWeb(query)),
        TextSpan(text: engine.label),
      ),
      LauncherApplication(:final name) => (
        _emphasized(name, query),
        TextSpan(text: l10n.launcherApplication),
      ),
      LauncherItem(:final name, :final address) => (
        _emphasized(name, query),
        _emphasized(address, query),
      ),
    };

    return Material(
      // As the grid marks its own selection.
      color: isSelected
          ? colorScheme.primary.withValues(alpha: 0.08)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: _radius,
        side: isSelected
            ? BorderSide(color: colorScheme.primary, width: 2)
            : BorderSide.none,
      ),
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        borderRadius: _radius,
        // The search field keeps the keyboard.
        canRequestFocus: false,
        onTap: () => onLaunch(origin()),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                SizedBox.square(
                  key: iconKey,
                  dimension: _iconSize,
                  child: LauncherItemIcon(item: item),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text.rich(
                        key: labelKey,
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge,
                      ),
                      Text.rich(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: secondary,
                      ),
                    ],
                  ),
                ),
                if (item is LauncherWebSearch)
                  SearchEngineMenu(
                    showsEngine: false,
                    onClosed: onEngineMenuClosed,
                  ),
                if (item is LauncherWebSearch && !isSelected)
                  Text('Ctrl ', style: secondary),
                if (isSelected || item is LauncherWebSearch)
                  ShellIcon(
                    MdiIcons.keyboardReturn,
                    size: 18,
                    color: colorScheme.onSurfaceVariant,
                  ),
                if (item is LauncherPage)
                  ExcludeFocus(
                    child: IconButton(
                      tooltip: l10n.browserForgetPage,
                      onPressed: () => ref
                          .read(browserVisitedPagesStateProvider.notifier)
                          .forget(item.page.url),
                      icon: const ShellIcon(MdiIcons.close, size: 18),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static TextSpan _emphasized(String text, String query) {
    const bold = TextStyle(fontWeight: FontWeight.bold);
    final spans = <TextSpan>[];
    var start = 0;
    for (final range in matchedLauncherRanges(text, query)) {
      spans
        ..add(TextSpan(text: text.substring(start, range.start)))
        ..add(TextSpan(text: range.textInside(text), style: bold));
      start = range.end;
    }
    return TextSpan(
      children: [
        ...spans,
        TextSpan(text: text.substring(start)),
      ],
    );
  }
}
