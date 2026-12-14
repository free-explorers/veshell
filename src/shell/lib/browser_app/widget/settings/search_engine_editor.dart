import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/widget/search_engine_icon.dart';
import 'package:shell/overview/widget/search/settings/setting_value_editor.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// Trailing summary of the `browser.searchEngine` property.
class SearchEngineValue extends ConsumerWidget {
  const SearchEngineValue({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      Text(ref.watch(browserSearchEngineProvider).label);
}

/// Picks the engine the Browser searches with.
class SearchEngineEditor extends ConsumerWidget
    implements SettingPropertyValueEditor<String> {
  const SearchEngineEditor({
    required this.path,
    required this.property,
    super.key,
  });

  @override
  final String path;

  @override
  final SettingProperty<String> property;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(browserSearchEngineProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final engine in BrowserSearchEngine.values)
          ListTile(
            leading: SearchEngineIcon(engine: engine),
            title: Text(engine.label),
            trailing: engine == current
                ? const ShellIcon(MdiIcons.check)
                : null,
            onTap: () {
              setBrowserSearchEngine(ref, engine);
              ExpandableContainer.of(context).toggle();
            },
          ),
      ],
    );
  }
}
