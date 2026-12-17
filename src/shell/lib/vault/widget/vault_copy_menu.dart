import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_copy_feedback.dart';

/// What of [account] of the vault [provider] can be copied, in a menu: its
/// user name, its password, its one-time code. The compositor puts it on the
/// clipboard; the button says a moment whether it did.
class VaultCopyMenu extends HookWidget {
  const VaultCopyMenu({
    required this.provider,
    required this.account,
    super.key,
  });

  final String provider;
  final VaultAccount account;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final feedback = useCopyFeedback();

    // As the Helm's header buttons: smaller than a row's icon.
    return PopupMenuButton<VaultField>(
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      iconSize: 20,
      tooltip: copyFeedbackTooltip(l10n, feedback.done, l10n.vaultCopy),
      icon: ShellIcon(copyFeedbackIcon(feedback.done, MdiIcons.contentCopy)),
      onSelected: (field) => unawaited(
        feedback.copy(() => VaultRequests.copy(provider, account.id, field)),
      ),
      itemBuilder: (context) => [
        if (account.userName.isNotEmpty)
          PopupMenuItem(
            value: VaultField.userName,
            child: Text(l10n.vaultCopyUserName),
          ),
        PopupMenuItem(
          value: VaultField.password,
          child: Text(l10n.vaultCopyPassword),
        ),
        if (account.hasTotp)
          PopupMenuItem(
            value: VaultField.totp,
            child: Text(l10n.vaultCopyCode),
          ),
      ],
    );
  }
}
