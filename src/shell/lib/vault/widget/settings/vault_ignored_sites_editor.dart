import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/widget/search/settings/setting_value_editor.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/widget/vault_account_list.dart';

/// Trailing summary of the `passwordManagers.ignoredSites` property.
class VaultIgnoredSitesValue extends ConsumerWidget {
  const VaultIgnoredSitesValue({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(vaultIgnoredSitesProvider).length;
    return Text(count == 0 ? context.l10n.none : '$count');
  }
}

/// The sites whose logins are not announced: removing one announces them
/// again. Added from the list of a page's accounts.
class VaultIgnoredSitesEditor extends ConsumerWidget
    implements SettingPropertyValueEditor<List<String>> {
  const VaultIgnoredSitesEditor({
    required this.path,
    required this.property,
    super.key,
  });

  @override
  final String path;

  @override
  final SettingProperty<List<String>> property;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sites = ref.watch(vaultIgnoredSitesProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (sites.isEmpty) ListTile(title: Text(context.l10n.none)),
        for (final site in sites)
          ListTile(
            title: Text(vaultSiteLabel(site)),
            trailing: IconButton(
              tooltip: context.l10n.delete,
              onPressed: () => setVaultSiteIgnored(ref, site, ignored: false),
              icon: const ShellIcon(MdiIcons.close),
            ),
          ),
      ],
    );
  }
}
