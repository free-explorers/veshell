import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/widget/search/settings/setting_value_editor.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The localized label of a cookie policy.
String browserCookiePolicyLabel(
  AppLocalizations l10n,
  BrowserCookiePolicy policy,
) => switch (policy) {
  BrowserCookiePolicy.all => l10n.browserCookiesAll,
  BrowserCookiePolicy.noThirdParty => l10n.browserCookiesNoThirdParty,
  BrowserCookiePolicy.none => l10n.browserCookiesNone,
};

/// Trailing summary of the `browser.cookies` property.
class BrowserCookiePolicyValue extends ConsumerWidget {
  const BrowserCookiePolicyValue({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Text(
    browserCookiePolicyLabel(
      context.l10n,
      ref.watch(browserCookiePolicyProvider),
    ),
  );
}

/// Picks which cookies the Browser's pages accept.
class BrowserCookiePolicyEditor extends ConsumerWidget
    implements SettingPropertyValueEditor<String> {
  const BrowserCookiePolicyEditor({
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
    final current = ref.watch(browserCookiePolicyProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final policy in BrowserCookiePolicy.values)
          ListTile(
            title: Text(browserCookiePolicyLabel(context.l10n, policy)),
            trailing: policy == current
                ? const ShellIcon(MdiIcons.check)
                : null,
            onTap: () {
              setBrowserCookiePolicy(ref, policy);
              ExpandableContainer.of(context).toggle();
            },
          ),
      ],
    );
  }
}
