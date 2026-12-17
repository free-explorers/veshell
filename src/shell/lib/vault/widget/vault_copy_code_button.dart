import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// How long the button says what copying did.
const _copiedFor = Duration(seconds: 3);

/// Copies an account's one-time code with [onCopy], through the compositor:
/// the shell never sees it. A check says it is done.
class VaultCopyCodeButton extends HookWidget {
  const VaultCopyCodeButton({required this.onCopy, super.key});

  final Future<void> Function() onCopy;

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

    Future<void> copy() async {
      bool copied;
      try {
        await onCopy();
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

    return IconButton(
      key: const ValueKey('vault-copy-code'),
      tooltip: switch (done.value) {
        true => l10n.vaultCopied,
        false => l10n.vaultCannotRead,
        null => l10n.vaultCopyCode,
      },
      onPressed: copy,
      icon: ShellIcon(switch (done.value) {
        true => MdiIcons.check,
        false => MdiIcons.alertCircleOutline,
        null => MdiIcons.twoFactorAuthentication,
      }),
    );
  }
}
