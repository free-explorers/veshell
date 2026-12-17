import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/widget/vault_copy_feedback.dart';

/// Copies an account's one-time code with [onCopy], through the compositor:
/// the shell never sees it. A check says it is done.
class VaultCopyCodeButton extends HookWidget {
  const VaultCopyCodeButton({required this.onCopy, super.key});

  final Future<void> Function() onCopy;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final feedback = useCopyFeedback();

    return IconButton(
      key: const ValueKey('vault-copy-code'),
      tooltip: copyFeedbackTooltip(l10n, feedback.done, l10n.vaultCopyCode),
      onPressed: () => feedback.copy(onCopy),
      icon: ShellIcon(
        copyFeedbackIcon(feedback.done, MdiIcons.twoFactorAuthentication),
      ),
    );
  }
}
