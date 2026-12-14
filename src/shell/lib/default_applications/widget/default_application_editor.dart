import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/default_applications/provider/default_applications.dart';
import 'package:shell/overview/widget/search/settings/setting_value_editor.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/settings/provider/settings_properties.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// Trailing summary of a default application: its name, or its id once it is
/// no longer installed.
class DefaultApplicationValue extends ConsumerWidget {
  const DefaultApplicationValue({required this.role, super.key});

  final DefaultApplication role;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = ref.watch(defaultApplicationIdProvider(role));
    final entry = ref.watch(localizedDesktopEntriesProvider).value?[id];
    return Text(entry?.entries[DesktopEntryKey.name.string] ?? id);
  }
}

/// Picks the application chosen for [role] among those that open the same
/// things; picking one saves it and folds the editor.
class DefaultApplicationEditor extends ConsumerWidget
    implements SettingPropertyValueEditor<String> {
  const DefaultApplicationEditor({
    required this.role,
    required this.path,
    required this.property,
    super.key,
  });

  final DefaultApplication role;

  @override
  final String path;

  @override
  final SettingProperty<String> property;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(defaultApplicationIdProvider(role));
    final choices =
        ref.watch(defaultApplicationChoicesProvider(role)).value ?? const [];
    return ListView(
      shrinkWrap: true,
      children: [
        for (final entry in choices)
          if (entry.desktopEntry.id case final id?)
            ListTile(
              leading: SizedBox.square(
                dimension: 24,
                child: AppIconById(id: id),
              ),
              title: Text(entry.entries[DesktopEntryKey.name.string] ?? id),
              trailing: id == current ? const ShellIcon(MdiIcons.check) : null,
              onTap: () {
                ref
                    .read(settingsPropertiesProvider.notifier)
                    .updateProperty(path, property.serializeValue(id));
                ExpandableContainer.of(context).toggle();
              },
            ),
      ],
    );
  }
}
