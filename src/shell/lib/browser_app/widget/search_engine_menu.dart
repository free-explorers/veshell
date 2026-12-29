import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/widget/search_engine_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The search engine in use; picks another (`browser.searchEngine`).
class SearchEngineMenu extends HookConsumerWidget {
  const SearchEngineMenu({
    required this.onClosed,
    this.showsEngine = true,
    super.key,
  });

  /// After an engine was picked, or the menu dismissed: the search box takes
  /// the keyboard back.
  final VoidCallback onClosed;

  /// Whether it shows the engine's logo; beside it otherwise.
  final bool showsEngine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(browserSearchEngineProvider);
    // The one in use takes the keyboard as the menu opens: the arrows walk
    // the menu, and Escape closes it.
    final currentFocus = useFocusNode(debugLabel: 'search engine');
    return MenuAnchor(
      consumeOutsideTap: true,
      onOpen: () => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (currentFocus.context != null) {
          currentFocus.requestFocus();
        }
      }),
      onClose: onClosed,
      menuChildren: [
        for (final engine in BrowserSearchEngine.values)
          MenuItemButton(
            focusNode: engine == current ? currentFocus : null,
            leadingIcon: SearchEngineIcon(engine: engine),
            trailingIcon: engine == current
                ? const ShellIcon(MdiIcons.check, size: 18)
                : null,
            onPressed: () => setBrowserSearchEngine(ref, engine),
            child: Text(engine.label),
          ),
      ],
      builder: (context, controller, _) => Padding(
        padding: const EdgeInsetsDirectional.only(start: 8, end: 4),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          canRequestFocus: false,
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: Tooltip(
            message: context.l10n.browserSearchEngine,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showsEngine) SearchEngineIcon(engine: current),
                  const ShellIcon(MdiIcons.menuDown, size: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
