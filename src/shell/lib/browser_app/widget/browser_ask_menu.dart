import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/provider/browser_asks.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The context menu of a page, or the options of one of its lists
/// (`<select>`), opened where the page says. Closed without a choice, it is
/// answered as refused.
class BrowserAskMenu extends HookConsumerWidget {
  const BrowserAskMenu({
    required this.asked,
    required this.focusNode,
    super.key,
  });

  final BrowserAskedMessage asked;

  /// The tile's: it has the keyboard back once the menu closes.
  final FocusNode focusNode;

  /// The height a list's options scroll past.
  static const double _maxListHeight = 400;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asks = ref.read(browserAsksProvider.notifier);
    final controller = useMemoized(MenuController.new);
    // The keyboard while the menu is open and no entry has it.
    final menuFocus = useFocusNode();
    // The list's chosen option, or the menu's first entry.
    final entryFocus = useFocusNode();
    final ask = asked.ask;

    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) {
          return;
        }
        controller.open();
        menuFocus.requestFocus();
        if (ask is BrowserSelectAsk) {
          // Laid out with the menu, on the next frame.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (entryFocus.context case final option? when option.mounted) {
              // The menu alone: it lies in the tile, which must not move.
              Scrollable.maybeOf(option)?.position.ensureVisible(
                option.findRenderObject()!,
                alignment: 0.5,
              );
              entryFocus.requestFocus();
            }
          });
        }
      });
      return null;
    }, const []);

    final (Rect anchor, List<Widget> children) = switch (ask) {
      BrowserSelectAsk(
        :final x,
        :final y,
        :final width,
        :final height,
        :final options,
      ) =>
        (
          Rect.fromLTWH(x, y, width, height),
          _options(context, asks, options, entryFocus),
        ),
      BrowserMenuAsk(:final x, :final y, :final entries) => (
        Rect.fromLTWH(x, y, 0, 0),
        _entries(context, asks, entries, entryFocus),
      ),
      _ => (Rect.zero, const <Widget>[]),
    };

    return Stack(
      children: [
        // A press outside closes the menu, and does nothing to the page.
        const Positioned.fill(child: AbsorbPointer()),
        // The page's coordinates are left-based.
        Positioned.fromRect(
          rect: anchor,
          child: MenuAnchor(
            controller: controller,
            consumeOutsideTap: true,
            style: ask is BrowserSelectAsk
                ? const MenuStyle(
                    maximumSize: WidgetStatePropertyAll(
                      Size(double.infinity, _maxListHeight),
                    ),
                  )
                : null,
            onClose: () {
              focusNode.requestFocus();
              // An entry chosen answers as the frame ends: what it left
              // unanswered is refused on the next.
              final binding = WidgetsBinding.instance;
              binding.addPostFrameCallback((_) {
                binding
                  ..addPostFrameCallback(
                    (_) => asks.answer(asked, const BrowserAnswer()),
                  )
                  ..scheduleFrame();
              });
            },
            menuChildren: [
              // A list is as wide as its field, at least.
              SizedBox(width: anchor.width),
              ...children,
            ],
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape):
                    controller.close,
                const SingleActivator(LogicalKeyboardKey.arrowDown):
                    entryFocus.requestFocus,
                const SingleActivator(LogicalKeyboardKey.arrowUp):
                    entryFocus.requestFocus,
              },
              child: Focus(
                focusNode: menuFocus,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _options(
    BuildContext context,
    BrowserAsks asks,
    List<BrowserSelectOption> options,
    FocusNode entryFocus,
  ) {
    final theme = Theme.of(context);
    final selected = options.indexWhere((option) => option.selected);
    final focused = selected != -1
        ? selected
        : options.indexWhere((option) => option.enabled && !option.group);
    return [
      for (final (index, option) in options.indexed)
        if (option.group)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Text(
              option.label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          MenuItemButton(
            focusNode: index == focused ? entryFocus : null,
            style: option.selected
                ? MenuItemButton.styleFrom(
                    foregroundColor: theme.colorScheme.primary,
                  )
                : null,
            trailingIcon: option.selected
                ? ShellIcon(MdiIcons.check, color: theme.colorScheme.primary)
                : null,
            onPressed: option.enabled
                ? () => asks.answer(
                    asked,
                    BrowserAnswer(accepted: true, index: index),
                  )
                : null,
            child: Padding(
              padding: EdgeInsetsDirectional.only(start: option.child ? 12 : 0),
              child: Text(option.label),
            ),
          ),
    ];
  }

  List<Widget> _entries(
    BuildContext context,
    BrowserAsks asks,
    List<BrowserMenuEntry> entries,
    FocusNode entryFocus,
  ) {
    final first = entries.indexWhere(
      (entry) => entry.enabled && entry.action.isNotEmpty,
    );
    return [
      for (final (index, entry) in entries.indexed)
        if (entry.action.isEmpty)
          const Divider()
        else if (_entryLook(context, entry.action) case (
          final label,
          final icon,
        ))
          MenuItemButton(
            focusNode: index == first ? entryFocus : null,
            leadingIcon: ShellIcon(icon),
            onPressed: entry.enabled
                ? () => asks.answer(
                    asked,
                    BrowserAnswer(accepted: true, text: entry.action),
                  )
                : null,
            child: Text(label),
          ),
    ];
  }

  /// The words and icon of a context menu's entry; null for one the shell does
  /// not know.
  static (String, IconData)? _entryLook(BuildContext context, String action) {
    final l10n = context.l10n;
    final material = MaterialLocalizations.of(context);
    return switch (action) {
      'openLink' => (l10n.browserOpenLinkInNewTab, MdiIcons.openInNew),
      'copyLink' => (l10n.copyLink, MdiIcons.linkVariant),
      'saveLink' => (l10n.browserSaveLink, MdiIcons.download),
      'openImage' => (l10n.browserOpenImage, MdiIcons.openInNew),
      'copyImage' => (l10n.browserCopyImage, MdiIcons.contentCopy),
      'copyImageAddress' => (
        l10n.browserCopyImageAddress,
        MdiIcons.linkVariant,
      ),
      'saveImage' => (l10n.browserSaveImage, MdiIcons.download),
      'openMedia' => (l10n.browserOpenMedia, MdiIcons.openInNew),
      'copyMediaAddress' => (
        l10n.browserCopyMediaAddress,
        MdiIcons.linkVariant,
      ),
      'saveMedia' => (l10n.browserSaveMedia, MdiIcons.download),
      'play' => (l10n.play, MdiIcons.play),
      'pause' => (l10n.pause, MdiIcons.pause),
      'mute' => (l10n.browserToggleSound, MdiIcons.volumeOff),
      'loop' => (l10n.repeat, MdiIcons.repeat),
      'controls' => (l10n.browserToggleControls, MdiIcons.tuneVariant),
      'fullscreen' => (l10n.fullscreen, MdiIcons.fullscreen),
      'back' => (l10n.previous, MdiIcons.arrowLeft),
      'forward' => (l10n.next, MdiIcons.arrowRight),
      'stop' => (l10n.stop, MdiIcons.close),
      'reload' => (l10n.browserReload, MdiIcons.reload),
      'savePage' => (l10n.browserSavePage, MdiIcons.contentSaveOutline),
      'cut' => (material.cutButtonLabel, MdiIcons.contentCut),
      'copy' => (material.copyButtonLabel, MdiIcons.contentCopy),
      'paste' => (material.pasteButtonLabel, MdiIcons.contentPaste),
      'pasteAsPlainText' => (
        l10n.browserPasteAsPlainText,
        MdiIcons.clipboardTextOutline,
      ),
      'delete' => (l10n.delete, MdiIcons.delete),
      'selectAll' => (material.selectAllButtonLabel, MdiIcons.selectAll),
      _ => null,
    };
  }
}
