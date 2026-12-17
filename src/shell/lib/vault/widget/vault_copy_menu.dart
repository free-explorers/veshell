import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vaults.dart';

/// How long the button says what copying did.
const _copiedFor = Duration(seconds: 3);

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
    // Copied (true), or not (false), a moment ago.
    final done = useState<bool?>(null);
    final timer = useRef<Timer?>(null);
    useEffect(
      () =>
          () => timer.value?.cancel(),
      const [],
    );

    Future<void> copy(VaultField field) async {
      bool copied;
      try {
        await VaultRequests.copy(provider, account.id, field);
        copied = true;
      } on PlatformException {
        copied = false;
      }
      if (!context.mounted) {
        return;
      }
      done.value = copied;
      timer.value?.cancel();
      timer.value = Timer(_copiedFor, () {
        if (context.mounted) {
          done.value = null;
        }
      });
    }

    // As the Helm's header buttons: smaller than a row's icon.
    return PopupMenuButton<VaultField>(
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      iconSize: 20,
      tooltip: switch (done.value) {
        true => l10n.vaultCopied,
        false => l10n.vaultCannotRead,
        null => l10n.vaultCopy,
      },
      icon: ShellIcon(switch (done.value) {
        true => MdiIcons.check,
        false => MdiIcons.alertCircleOutline,
        null => MdiIcons.contentCopy,
      }),
      onSelected: (field) => unawaited(copy(field)),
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
