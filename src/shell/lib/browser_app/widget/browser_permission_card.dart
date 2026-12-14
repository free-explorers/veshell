import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_asks.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/tile_question.dart';

/// What a site would like to do. The page goes on meanwhile, with the
/// keyboard: an answer is a click, never a key typed in the page.
class BrowserPermissionCard extends HookConsumerWidget {
  const BrowserPermissionCard({required this.asked, super.key});

  final BrowserAskedMessage asked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final ask = asked.ask;
    if (ask is! BrowserPermissionAsk) {
      return const SizedBox.shrink();
    }
    final permission = ask.permission;
    final asks = ref.read(browserAsksProvider.notifier);
    final isPrivate = asks.isPrivate(asked.tileId);
    // A site that notifies does on every visit; where the user is, or the
    // camera, is for this time.
    final remember = useState(
      !isPrivate && permission == BrowserPermission.notifications,
    );
    final site = browserDisplayUrl(asked.origin);
    void answer({required bool allowed}) => asks.answer(
      asked,
      BrowserAnswer(accepted: allowed),
      remember: remember.value,
    );

    return TileQuestionCard(
      title: switch (permission) {
        BrowserPermission.notifications => l10n.browserAsksNotifications(site),
        BrowserPermission.geolocation => l10n.browserAsksLocation(site),
        BrowserPermission.camera => l10n.browserAsksCamera(site),
        BrowserPermission.microphone => l10n.browserAsksMicrophone(site),
        BrowserPermission.cameraAndMicrophone =>
          l10n.browserAsksCameraAndMicrophone(site),
        BrowserPermission.clipboard => l10n.browserAsksClipboard(site),
      },
      content: isPrivate
          ? null
          : CheckboxListTile(
              value: remember.value,
              onChanged: (value) => remember.value = value ?? false,
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              horizontalTitleGap: 4,
              dense: true,
              title: Text(l10n.browserRememberAnswer),
            ),
      actions: [
        TextButton(
          onPressed: () => answer(allowed: false),
          child: Text(l10n.deny),
        ),
        FilledButton(
          onPressed: () => answer(allowed: true),
          child: Text(l10n.allow),
        ),
      ],
    );
  }
}
