import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/default_applications/provider/default_applications.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/widget/vault_address_list.dart';

/// What [account] is for, by its first address: its application's icon (a
/// generic one while it is not installed); for a site, its icon once visited
/// in Web (kept on this machine, never fetched for the list), else the
/// default browser's; an account's for any other entry, one without an
/// address included.
class VaultAccountIcon extends ConsumerWidget {
  const VaultAccountIcon(this.account, {this.size = 24, super.key});

  final VaultAccount account;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (vaultAddressApp(account.url) case final app?) {
      return SizedBox.square(
        dimension: size,
        child: AppIconById(
          id: app,
          fallback: ShellIcon(MdiIcons.application, size: size),
        ),
      );
    }
    final site = Uri.tryParse(account.url);
    if (site == null ||
        !(site.isScheme('http') || site.isScheme('https')) ||
        site.host.isEmpty) {
      return ShellIcon(MdiIcons.accountKey, size: size);
    }
    final favicon = ref.watch(
      browserVisitedPagesStateProvider.select(
        (pages) => pages.iconsOf(account.url).favicon,
      ),
    );
    if (favicon.isEmpty || !File(favicon).existsSync()) {
      return SizedBox.square(
        dimension: size,
        child: AppIconById(
          id: ref.watch(
            defaultApplicationIdProvider(DefaultApplication.webBrowser),
          ),
          fallback: ShellIcon(MdiIcons.web, size: size),
        ),
      );
    }
    return SizedBox.square(
      dimension: size,
      child: AppIconByPath(path: favicon),
    );
  }
}
