import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:shell/l10n/l10n.dart';

/// How long a button says what copying did.
const _copiedFor = Duration(seconds: 3);

/// What a copy button says of its last copy: `done`, copied (true) or not
/// (false) a moment ago, else null; `copy` runs one and says it.
typedef CopyFeedback = ({
  bool? done,
  Future<void> Function(Future<void> Function() copying) copy,
});

/// The feedback of a button copying through the compositor, which says for
/// a moment whether the copy was done.
CopyFeedback useCopyFeedback() {
  final done = useState<bool?>(null);
  final timer = useRef<Timer?>(null);
  final context = useContext();
  useEffect(
    () =>
        () => timer.value?.cancel(),
    const [],
  );

  Future<void> copy(Future<void> Function() copying) async {
    bool copied;
    try {
      await copying();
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

  return (done: done.value, copy: copy);
}

/// The tooltip of a copy button: [idle] until it copied.
String copyFeedbackTooltip(AppLocalizations l10n, bool? done, String idle) =>
    switch (done) {
      true => l10n.vaultCopied,
      false => l10n.vaultCannotRead,
      null => idle,
    };

/// The icon of a copy button: [idle] until it copied.
IconData copyFeedbackIcon(bool? done, IconData idle) => switch (done) {
  true => MdiIcons.check,
  false => MdiIcons.alertCircleOutline,
  null => idle,
};
