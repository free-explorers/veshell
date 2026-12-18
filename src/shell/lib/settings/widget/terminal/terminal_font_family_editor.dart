import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/widget/search/settings/setting_value_editor.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/settings/provider/installed_monospace_fonts.dart';
import 'package:shell/settings/provider/settings_properties.dart';
import 'package:shell/settings/provider/state/terminal_font_setting.dart';
import 'package:shell/settings/widget/primitive/dropdown_setting_editor.dart';
import 'package:shell/shared/widget/expandable_container.dart';

/// Picks the terminal's family among the installed monospace ones, each
/// written in itself, or the system's monospace font (an empty value).
///
/// A configured family that is no longer installed stays listed, so that it
/// can be seen and replaced.
class TerminalFontFamilyEditor extends HookConsumerWidget
    implements SettingPropertyValueEditor<String> {
  const TerminalFontFamilyEditor({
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
    final stored = ref.watch(terminalFontFamilySettingProvider);
    final installed =
        ref.watch(monospaceFontFamiliesProvider).value ?? const [];
    final draft = useState(stored);
    useEffect(() {
      draft.value = stored;
      return null;
    }, [stored]);

    final families = [...installed];
    if (stored.isNotEmpty && !families.contains(stored)) {
      families
        ..add(stored)
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }
    return DropdownSettingEditor<String>(
      dropdownKey: ValueKey('${draft.value}|${families.join(',')}'),
      value: draft.value,
      decoration: InputDecoration(filled: true, labelText: property.name),
      items: [
        DropdownMenuItem(
          value: '',
          child: Text(context.l10n.terminalFontSystemDefault),
        ),
        for (final family in families)
          DropdownMenuItem(
            value: family,
            child: Text(
              family,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: family),
            ),
          ),
      ],
      onChanged: (family) {
        if (family != null) {
          draft.value = family;
        }
      },
      onConfirm: () {
        ref
            .read(settingsPropertiesProvider.notifier)
            .updateProperty(path, property.serializeValue(draft.value));
        ExpandableContainer.maybeOf(context)?.collapse();
      },
    );
  }
}

/// Trailing summary of the `terminal.fontFamily` property.
class TerminalFontFamilyValue extends ConsumerWidget {
  const TerminalFontFamilyValue({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final family = ref.watch(terminalFontFamilySettingProvider);
    return family.isEmpty
        ? Text(context.l10n.terminalFontSystemDefault)
        : Text(family, style: TextStyle(fontFamily: family));
  }
}
