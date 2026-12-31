import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_asks.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/form/password_field.dart';
import 'package:shell/shared/widget/tile_question.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// Takes the keyboard from the page when it has it, or gets it: to [first] in
/// the question's [scope]; gives it back to the page ([focusNode]) after.
void _useKeyboardOf(
  FocusNode focusNode, {
  required FocusScopeNode scope,
  required FocusNode first,
}) {
  final context = useContext();
  useEffect(() {
    void take() {
      if (context.mounted && focusNode.hasPrimaryFocus) {
        (scope.focusedChild ?? first).requestFocus();
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => take());
    focusNode.addListener(take);
    return () {
      focusNode.removeListener(take);
      if (scope.hasFocus && focusNode.canRequestFocus) {
        focusNode.requestFocus();
      }
    };
  }, const []);
}

/// What the shell asks before the page of tile [windowId] becomes private, or
/// no longer is: it loads again.
class BrowserPrivacyDialog extends HookConsumerWidget {
  const BrowserPrivacyDialog({
    required this.windowId,
    required this.focusNode,
    super.key,
  });

  final ApplicationTileId windowId;

  /// The tile's: the page has the keyboard while it has.
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scope = useFocusScopeNode();
    final first = useFocusNode();
    _useKeyboardOf(focusNode, scope: scope, first: first);
    final private = ref.watch(
      applicationTileStateProvider(windowId).select((window) => window.private),
    );
    final question = ref.read(
      browserPrivacyQuestionProvider(windowId).notifier,
    );
    return TileQuestion(
      focusScopeNode: scope,
      title: private ? l10n.browserLeavePrivate : l10n.browserMakePrivate,
      content: Text(
        [
          if (private)
            l10n.browserLeavePrivateDescription
          else
            l10n.browserMakePrivateDescription,
          if (ref.watch(browserPagesTogetherProvider(windowId)) > 1)
            l10n.browserPrivacyOtherPages,
        ].join('\n\n'),
      ),
      onCancel: question.cancel,
      actions: [
        TextButton(onPressed: question.cancel, child: Text(l10n.cancel)),
        FilledButton(
          focusNode: first,
          onPressed: question.accept,
          child: Text(l10n.browserReload),
        ),
      ],
    );
  }
}

/// A question the page waits for: `alert`, `confirm`, `prompt`, leaving it,
/// and the user name and password of a server.
///
/// It takes the keyboard from the page ([focusNode], the tile's) when the page
/// has it, or gets it: a page of another tile never takes what is typed
/// elsewhere.
class BrowserQuestion extends HookConsumerWidget {
  const BrowserQuestion({
    required this.asked,
    required this.focusNode,
    super.key,
  });

  final BrowserAskedMessage asked;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final ask = asked.ask;
    final scope = useFocusScopeNode();
    // What takes the keyboard first: the field to fill, else the answer.
    final first = useFocusNode();
    final passwordFocus = useFocusNode();
    final text = useTextEditingController(
      text: switch (ask) {
        BrowserPromptAsk(:final text) => text,
        BrowserAuthAsk(:final user) => user,
        _ => '',
      },
    );
    final password = useTextEditingController();

    _useKeyboardOf(focusNode, scope: scope, first: first);

    void answer(BrowserAnswer answer) =>
        ref.read(browserAsksProvider.notifier).answer(asked, answer);
    void refuse() => answer(const BrowserAnswer());
    void accept() => answer(
      BrowserAnswer(accepted: true, text: text.text, password: password.text),
    );

    Widget acceptButton(String label, {bool isFirst = true}) => FilledButton(
      focusNode: isFirst ? first : null,
      onPressed: accept,
      child: Text(label),
    );
    final cancelButton = TextButton(
      onPressed: refuse,
      child: Text(l10n.cancel),
    );
    final site = browserDisplayUrl(asked.origin);

    return switch (ask) {
      BrowserAlertAsk(:final message) => TileQuestion(
        focusScopeNode: scope,
        title: l10n.browserPageSays(site),
        content: Text(message),
        onCancel: refuse,
        actions: [acceptButton(l10n.ok)],
      ),
      BrowserConfirmAsk(:final message) => TileQuestion(
        focusScopeNode: scope,
        title: l10n.browserPageSays(site),
        content: Text(message),
        onCancel: refuse,
        actions: [cancelButton, acceptButton(l10n.ok)],
      ),
      BrowserPromptAsk(:final message) => TileQuestion(
        focusScopeNode: scope,
        title: l10n.browserPageSays(site),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            if (message.isNotEmpty) Text(message),
            TextField(
              controller: text,
              focusNode: first,
              onSubmitted: (_) => accept(),
            ),
          ],
        ),
        onCancel: refuse,
        actions: [cancelButton, acceptButton(l10n.ok, isFirst: false)],
      ),
      BrowserLeaveAsk() => TileQuestion(
        focusScopeNode: scope,
        title: l10n.browserLeavePage,
        content: Text(l10n.browserLeavePageDescription),
        onCancel: refuse,
        actions: [cancelButton, acceptButton(l10n.browserLeave)],
      ),
      BrowserAuthAsk(:final host, :final realm, :final proxy, :final retry) =>
        TileQuestion(
          focusScopeNode: scope,
          title: proxy
              ? l10n.browserSignInToProxy(host)
              : l10n.browserSignInTo(host),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              if (realm.isNotEmpty) Text(realm),
              if (retry)
                Text(
                  l10n.browserSignInRefused,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              TextField(
                controller: text,
                focusNode: first,
                autocorrect: false,
                decoration: InputDecoration(labelText: l10n.browserUserName),
                onSubmitted: (_) => passwordFocus.requestFocus(),
              ),
              PasswordField(
                controller: password,
                focusNode: passwordFocus,
                labelText: l10n.password,
                onSubmitted: (_) => accept(),
              ),
            ],
          ),
          onCancel: refuse,
          actions: [
            cancelButton,
            acceptButton(l10n.browserSignIn, isFirst: false),
          ],
        ),
      _ => const SizedBox.shrink(),
    };
  }
}
