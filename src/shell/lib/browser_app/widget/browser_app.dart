import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/widget/browser_asks_layer.dart';
import 'package:shell/browser_app/widget/browser_field_logins.dart';
import 'package:shell/browser_app/widget/browser_new_page.dart';
import 'package:shell/browser_app/widget/browser_question.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// Web in an open tile, until its page's window comes (see
/// `docs/specifications/browser.md`): the new page while the tile has no
/// address, and as it was while the page it opens comes; the crash screen for
/// a page whose helper went away; an empty page meanwhile otherwise (the
/// tile shows its placeholder while a page it resumes opens).
///
/// Once the window comes, the tile shows it ([BrowserWindowView]).
class BrowserApp extends HookConsumerWidget {
  const BrowserApp({
    required this.windowId,
    required this.state,
    required this.focusNode,
    this.isMirror = false,
    super.key,
  });

  final ApplicationTileId windowId;
  final BrowserNativeState state;
  final FocusNode focusNode;

  /// Drawn again elsewhere (the tile's face in a tile grab): it opens nothing
  /// and takes no input.
  final bool isMirror;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final hasCrashed = ref.watch(
      browserPageStateProvider(
        windowId,
      ).select((page) => page?.hasCrashed ?? false),
    );
    final hasAddress = state.url.isNotEmpty;
    useListenable(focusNode);

    // The new page, kept as it was once it opens a page, until the page's
    // window replaces it.
    final newPage = useRef<BrowserNativeState?>(null);
    if (!hasAddress) {
      newPage.value = state;
    } else if (hasCrashed) {
      newPage.value = null;
    }

    // The tile's size as last laid out: the page's window opens at it.
    final size = useRef<Size?>(null);
    // The page opens as soon as the tile has an address, once the tile is laid
    // out; a crashed one waits for the user to reload it.
    useEffect(() {
      if (isMirror || !hasAddress || hasCrashed) {
        return null;
      }
      var cancelled = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (cancelled) {
          return;
        }
        unawaited(
          BrowserPages.open(
            windowId,
            state.url,
            private: state.private,
            blockAds: state.blockAds,
            thirdPartyCookies: state.thirdPartyCookies,
            size: size.value,
          ),
        );
      });
      return () => cancelled = true;
    }, [hasAddress, hasCrashed]);

    return LayoutBuilder(
      builder: (context, constraints) {
        size.value = constraints.biggest;
        if (newPage.value case final shown?) {
          // On the native applications' background.
          return Material(
            color: colors.surfaceContainerLowest,
            child: Focus(
              focusNode: focusNode,
              child: BrowserNewPage(
                windowId: windowId,
                state: shown,
                isFocused: focusNode.hasFocus,
                takesInput: !isMirror,
              ),
            ),
          );
        }
        if (isMirror) {
          return ColoredBox(color: colors.surface);
        }
        return _BrowserOverlays(
          windowId: windowId,
          state: state,
          focusNode: focusNode,
          onReload: () {
            ref.read(browserPageStateProvider(windowId).notifier).reset();
          },
          child: ColoredBox(color: colors.surface),
        );
      },
    );
  }
}

/// The page's window in its tile, with what the shell draws over it.
class BrowserWindowView extends StatelessWidget {
  const BrowserWindowView({
    required this.windowId,
    required this.state,
    required this.focusNode,
    required this.child,
    super.key,
  });

  final ApplicationTileId windowId;
  final BrowserNativeState state;
  final FocusNode focusNode;

  /// The page's window.
  final Widget child;

  @override
  Widget build(BuildContext context) => _BrowserOverlays(
    windowId: windowId,
    state: state,
    focusNode: focusNode,
    onReload: () => unawaited(BrowserPages.reload(windowId)),
    child: child,
  );
}

/// The load progress, the crash screen and what the page asks, over [child].
class _BrowserOverlays extends ConsumerWidget {
  const _BrowserOverlays({
    required this.windowId,
    required this.state,
    required this.focusNode,
    required this.onReload,
    required this.child,
  });

  final ApplicationTileId windowId;
  final BrowserNativeState state;
  final FocusNode focusNode;
  final VoidCallback onReload;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(browserPageStateProvider(windowId));
    // The address entry and the accounts, under the tile's tab
    // ([BrowserTabAddressEntry], [BrowserTabLogins]), give the page the
    // keyboard back as they close.
    void focusPage(bool? previous, bool next) {
      if ((previous ?? false) && !next) {
        focusNode.requestFocus();
      }
    }

    ref
      ..listen(browserAddressEntryProvider(windowId), focusPage)
      ..listen(browserLoginListProvider(windowId), focusPage);

    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (page != null && page.isLoading)
          Align(
            alignment: Alignment.topCenter,
            child: LinearProgressIndicator(
              value: page.progress > 0 ? page.progress : null,
              minHeight: 3,
            ),
          ),
        if (page != null && page.hasCrashed) _CrashedPage(onReload: onReload),
        BrowserFieldLogins(windowId: windowId),
        BrowserAsksLayer(windowId: windowId, focusNode: focusNode),
        if (ref.watch(browserPrivacyQuestionProvider(windowId)))
          BrowserPrivacyDialog(windowId: windowId, focusNode: focusNode),
      ],
    );
  }
}

/// Loads what was typed in [windowId]'s address entry (the address entry's
/// rules): the address is written to the tile, which opens a page without
/// one ([BrowserApp]) or loads it in the page there is. The entry closes.
void browserGo(WidgetRef ref, ApplicationTileId windowId, String text) {
  final state = ref.read(applicationTileStateProvider(windowId)).native?.state;
  if (state is! BrowserNativeState) {
    return;
  }
  final url = browserUrlForTyped(ref, text);
  if (url.isEmpty) {
    return;
  }
  ref
      .read(applicationTileStateProvider(windowId).notifier)
      .updateNativeState(state.copyWith(url: url, title: ''));
  if (state.url.isNotEmpty) {
    unawaited(BrowserPages.load(windowId, url));
  }
  ref.read(browserAddressEntryProvider(windowId).notifier).hide();
}

/// The address field: under the tile's tab (`Ctrl+L`), and in a new page's
/// placeholder (`BrowserNewPage`).
class BrowserAddressField extends HookWidget {
  const BrowserAddressField({
    required this.initialText,
    required this.onSubmitted,
    this.onCancel,
    this.focusNode,
    this.flat = false,
    this.menu = false,
    this.leading,
    super.key,
  });

  /// Lies in the page rather than over it (a new page's search box).
  final bool flat;

  /// Drawn as a menu, without margin (the entry under the tile's tab).
  final bool menu;

  /// In place of the globe at the start (the search engine's menu).
  final Widget? leading;

  /// Shown all selected, so typing replaces it.
  final String initialText;
  final ValueChanged<String> onSubmitted;

  /// Escape and a click outside; without it, Escape gives the initial text
  /// back.
  final VoidCallback? onCancel;

  /// The field's focus, when its owner gives it; else it takes the focus as
  /// it appears.
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final controller = useTextEditingController(text: initialText);
    final ownFocus = useFocusNode();
    final entryFocus = focusNode ?? ownFocus;
    void selectAll() => controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
    useEffect(() {
      selectAll();
      if (focusNode == null) {
        entryFocus.requestFocus();
      }
      return null;
    }, const []);
    // A new initial text (the page resumed elsewhere, renamed) replaces an
    // untouched one.
    useValueChanged<String, void>(initialText, (_, _) {
      controller.text = initialText;
      selectAll();
    });
    // Outlined in the primary color while it has the keyboard, as any
    // input the shell draws (the placeholder's too).
    useListenable(entryFocus);
    void cancel() {
      if (onCancel case final onCancel?) {
        onCancel();
        return;
      }
      controller.text = initialText;
      selectAll();
    }

    return Padding(
      padding: menu ? EdgeInsets.zero : const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Material(
          elevation: flat ? 0 : 3,
          color: menu
              ? Theme.of(context).colorScheme.surfaceContainer
              : Theme.of(context).colorScheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(menu ? 4 : 28),
            side: !menu && entryFocus.hasFocus
                ? BorderSide(
                    color: Theme.of(context).colorScheme.primary,
                    width: 2,
                  )
                : BorderSide.none,
          ),
          // Enter is the field's: an ancestor's activation (the placeholder's
          // card is an InkWell) would otherwise take it first.
          child: Shortcuts(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.enter):
                  DoNothingAndStopPropagationTextIntent(),
              SingleActivator(LogicalKeyboardKey.numpadEnter):
                  DoNothingAndStopPropagationTextIntent(),
            },
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): cancel,
              },
              child: TextField(
                controller: controller,
                focusNode: entryFocus,
                autocorrect: false,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.go,
                onSubmitted: onSubmitted,
                onTapOutside: switch (onCancel) {
                  final onCancel? => (_) => onCancel(),
                  null => null,
                },
                decoration: InputDecoration(
                  hintText: context.l10n.browserAddressHint,
                  prefixIcon: leading ?? const Icon(MdiIcons.web),
                  // Set in the address bar.
                  filled: false,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 16,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What a crashed page shows instead: the rest of the session goes on.
class _CrashedPage extends StatelessWidget {
  const _CrashedPage({required this.onReload});

  final VoidCallback onReload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surface,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 16,
          children: [
            Icon(
              MdiIcons.webOff,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            Text(
              context.l10n.browserPageCrashed,
              style: theme.textTheme.titleMedium,
            ),
            FilledButton.icon(
              onPressed: onReload,
              icon: const Icon(MdiIcons.reload),
              label: Text(context.l10n.browserReload),
            ),
          ],
        ),
      ),
    );
  }
}
