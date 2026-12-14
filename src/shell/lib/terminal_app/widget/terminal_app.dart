import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/widget/files_drag.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/terminal_app/model/terminal_palette.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';
import 'package:shell/terminal_app/model/terminal_state.serializable.dart';
import 'package:shell/terminal_app/provider/terminal_controller.dart';
import 'package:shell/terminal_app/provider/terminal_font.dart';
import 'package:shell/terminal_app/widget/terminal_atlas.dart';
import 'package:shell/terminal_app/widget/terminal_painter.dart';
import 'package:shell/wayland/widget/surface/surface_focus.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// The longest time between the clicks of a double or triple click.
const _multiClickDelay = Duration(milliseconds: 400);

/// The Terminal: a tile's shell, drawn by the shell from the grid the
/// compositor keeps.
///
/// The keys the shell does not bind go to the compositor, which types them
/// into the terminal; the pointer selects, scrolls the scrollback and opens
/// links, or goes to the application when it asked for the mouse.
class TerminalApp extends ConsumerWidget {
  const TerminalApp({
    required this.windowId,
    required this.state,
    required this.focusNode,
    super.key,
  });

  final ApplicationTileId windowId;
  final TerminalNativeState state;

  /// The tile's primary focus node: the terminal has the keyboard with it.
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOpen = ref.watch(
      applicationTileStateProvider(
        windowId,
      ).select((w) => w.native?.isOpen ?? false),
    );
    final palette = TerminalPalette.of(Theme.of(context).colorScheme);
    final font = ref.watch(terminalFontProvider).value;
    if (!isOpen || font == null) {
      // Closing: the tile shows the frame captured as it closed.
      return ColoredBox(color: palette.background);
    }
    return LayoutBuilder(
      builder: (context, constraints) => _TerminalView(
        windowId: windowId,
        cwd: state.cwd,
        focusNode: focusNode,
        size: constraints.biggest,
        palette: palette,
        font: font,
      ),
    );
  }
}

class _TerminalView extends HookConsumerWidget {
  const _TerminalView({
    required this.windowId,
    required this.cwd,
    required this.focusNode,
    required this.size,
    required this.palette,
    required this.font,
  });

  final ApplicationTileId windowId;
  final String cwd;
  final FocusNode focusNode;
  final Size size;
  final TerminalPalette palette;
  final TerminalFont font;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(terminalControllerProvider(windowId));
    final channel = ref.watch(terminalChannelProvider);
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toString();
    final metrics = useMemoized(() => TerminalMetrics.measure(font: font), [
      font,
    ]);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final atlas = useMemoized(
      () => TerminalGlyphAtlas(
        metrics: metrics,
        devicePixelRatio: devicePixelRatio,
      ),
      [metrics, devicePixelRatio],
    );
    useEffect(() => atlas.dispose, [atlas]);
    final (columns, rows) = metrics.gridOf(size);

    useEffect(() {
      channel.setPalette(palette);
      return null;
    }, [palette]);

    // The shell runs at the tile's size; the face drawn during a grab has the
    // same size and changes nothing.
    useEffect(() {
      unawaited(
        controller.ensureOpen(
          columns: columns,
          rows: rows,
          cellWidth: metrics.cellWidth,
          cellHeight: metrics.cellHeight,
          cwd: cwd,
          restoredLabel: (savedAt) => l10n.terminalSessionRestored(
            DateFormat.yMMMd(locale).add_Hm().format(savedAt),
          ),
        ),
      );
      return null;
    }, [controller, columns, rows]);

    final focused = useState(focusNode.hasPrimaryFocus);
    useEffect(() {
      void listener() {
        if (focused.value == focusNode.hasPrimaryFocus) {
          return;
        }
        focused.value = focusNode.hasPrimaryFocus;
        controller.setFocused(focused: focused.value);
      }

      focusNode.addListener(listener);
      // Only the node that has the keyboard says so: the tile's face during a
      // grab has a node of its own, never focused.
      if (focusNode.hasPrimaryFocus) {
        controller.setFocused(focused: true);
      }
      return () => focusNode.removeListener(listener);
    }, [focusNode, controller]);

    final searching = useState(false);
    final hoverLink = useState<TerminalLink?>(null);
    final menu = useMemoized(MenuController.new);
    // Where a right click asked the open menu to reopen, once closed.
    final reopenAt = useRef<Offset?>(null);
    final menuLink = useState<TerminalLink?>(null);

    Future<void> copy() async {
      final text = await controller.selectionText();
      if (text != null) {
        await Clipboard.setData(ClipboardData(text: text));
      }
    }

    Future<void> paste() async {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text != null) {
        controller.paste(text);
      }
    }

    void openLink(TerminalLink link) => unawaited(openTerminalLink(link.uri));

    bool localKey(KeyEvent event) {
      final keyboard = HardwareKeyboard.instance;
      final ctrl = keyboard.isControlPressed;
      final shift = keyboard.isShiftPressed;
      final alt = keyboard.isAltPressed;
      final key = event.logicalKey;
      if (ctrl && shift && !alt) {
        if (key == LogicalKeyboardKey.keyC) {
          unawaited(copy());
          return true;
        }
        if (key == LogicalKeyboardKey.keyV) {
          unawaited(paste());
          return true;
        }
        if (key == LogicalKeyboardKey.keyF) {
          searching.value = true;
          return true;
        }
        if (key == LogicalKeyboardKey.keyA) {
          controller.select('all', 0, 0);
          return true;
        }
      }
      if (shift && !ctrl && !alt) {
        if (key == LogicalKeyboardKey.insert) {
          unawaited(paste());
          return true;
        }
        if (key == LogicalKeyboardKey.pageUp) {
          controller.scrollPages(1);
          return true;
        }
        if (key == LogicalKeyboardKey.pageDown) {
          controller.scrollPages(-1);
          return true;
        }
      }
      return false;
    }

    // Pointer state: what the press started, and the clicks counted.
    final dragging = useRef<_Drag>(_Drag.none);
    final lastClick = useRef<(DateTime, int, int, int)?>(null);
    final scrollRest = useRef<double>(0);

    ({int column, int row, bool right}) cellAt(Offset position) =>
        metrics.cellAt(position, columns, rows);

    TerminalLink? linkAt(Offset position) {
      final cell = cellAt(position);
      final screen = controller.screen;
      return terminalLinkAt(screen, cell.row, cell.column);
    }

    void onPointerDown(PointerDownEvent event) {
      // A press while the menu is open closes it (the menu's own outside
      // tap, after this) and does nothing else; a right click opens it
      // again where it is, once closed.
      if (menu.isOpen) {
        if (event.buttons & kSecondaryButton != 0) {
          reopenAt.value = event.localPosition;
        }
        return;
      }
      focusNode.requestFocus();
      final keyboard = HardwareKeyboard.instance;
      final shift = keyboard.isShiftPressed;
      final cell = cellAt(event.localPosition);
      final screen = controller.screen;
      final reported = screen.mouse && !shift;
      if (event.buttons & kPrimaryButton != 0) {
        if (keyboard.isControlPressed && !reported) {
          final link = linkAt(event.localPosition);
          if (link != null) {
            openLink(link);
            return;
          }
        }
        if (reported) {
          dragging.value = _Drag.report;
          controller.mouse(
            'press',
            0,
            cell.column,
            cell.row,
            ctrl: keyboard.isControlPressed,
            alt: keyboard.isAltPressed,
          );
          return;
        }
        final now = DateTime.now();
        final previous = lastClick.value;
        var count = 1;
        if (previous != null &&
            now.difference(previous.$1) < _multiClickDelay &&
            previous.$3 == cell.column &&
            previous.$4 == cell.row) {
          count = previous.$2 % 3 + 1;
        }
        lastClick.value = (now, count, cell.column, cell.row);
        final action = switch (count) {
          1 when shift && screen.hasSelection => 'update',
          1 => 'start',
          2 => 'startWord',
          _ => 'startLine',
        };
        dragging.value = _Drag.select;
        controller.select(action, cell.column, cell.row, right: cell.right);
        return;
      }
      if (event.buttons & kSecondaryButton != 0) {
        if (reported) {
          dragging.value = _Drag.report;
          controller.mouse('press', 2, cell.column, cell.row);
          return;
        }
        menuLink.value = linkAt(event.localPosition);
        menu.open(position: event.localPosition);
        return;
      }
      if (event.buttons & kTertiaryButton != 0 && reported) {
        dragging.value = _Drag.report;
        controller.mouse('press', 1, cell.column, cell.row);
      }
    }

    void onPointerMove(PointerMoveEvent event) {
      final cell = cellAt(event.localPosition);
      switch (dragging.value) {
        case _Drag.select:
          controller.select('update', cell.column, cell.row, right: cell.right);
        case _Drag.report:
          final button = event.buttons & kPrimaryButton != 0
              ? 0
              : event.buttons & kSecondaryButton != 0
              ? 2
              : 1;
          controller.mouse('motion', button, cell.column, cell.row);
        case _Drag.none:
          break;
      }
    }

    void onPointerUp(PointerUpEvent event) {
      if (dragging.value == _Drag.report) {
        final cell = cellAt(event.localPosition);
        controller.mouse('release', 0, cell.column, cell.row);
      }
      dragging.value = _Drag.none;
    }

    void onHover(PointerHoverEvent event) {
      final link = linkAt(event.localPosition);
      if (link?.uri != hoverLink.value?.uri ||
          link?.row != hoverLink.value?.row) {
        hoverLink.value = link;
      }
      if (controller.screen.mouse) {
        final cell = cellAt(event.localPosition);
        controller.mouse('motion', null, cell.column, cell.row);
      }
    }

    void scrollBy(double pixels, Offset position) {
      scrollRest.value += pixels / metrics.cellHeight;
      final lines = scrollRest.value.truncate();
      if (lines == 0) {
        return;
      }
      scrollRest.value -= lines;
      final cell = cellAt(position);
      controller.scroll(
        lines,
        cell.column,
        cell.row,
        shift: HardwareKeyboard.instance.isShiftPressed,
      );
    }

    final grid = Listener(
      onPointerDown: onPointerDown,
      onPointerMove: onPointerMove,
      onPointerUp: onPointerUp,
      onPointerSignal: (event) {
        if (event is PointerScrollEvent) {
          GestureBinding.instance.pointerSignalResolver.register(event, (_) {
            // Up (a negative delta) goes back in the scrollback.
            scrollBy(-event.scrollDelta.dy, event.localPosition);
          });
        }
      },
      onPointerPanZoomUpdate: (event) =>
          scrollBy(event.localPanDelta.dy, event.localPosition),
      child: MouseRegion(
        cursor: hoverLink.value != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.text,
        onHover: onHover,
        onExit: (_) => hoverLink.value = null,
        child: RepaintBoundary(
          child: CustomPaint(
            size: size,
            painter: TerminalPainter(
              screen: controller.screen,
              metrics: metrics,
              atlas: atlas,
              palette: palette,
              focused: focused.value,
              link: hoverLink.value,
              repaint: controller,
            ),
          ),
        ),
      ),
    );

    MenuItemButton item(
      String label,
      IconData icon,
      VoidCallback? onPressed, [
      SingleActivator? shortcut,
    ]) => MenuItemButton(
      leadingIcon: ShellIcon(icon),
      shortcut: shortcut,
      onPressed: onPressed,
      child: Text(label),
    );
    final material = MaterialLocalizations.of(context);

    return SurfaceFocus(
      focusNode: focusNode,
      onLocalKey: localKey,
      child: Stack(
        children: [
          // Entries dragged from Files drop as their paths, quoted for the
          // shell, as a paste.
          DragTarget<FilesDragData>(
            onAcceptWithDetails: (details) {
              focusNode.requestFocus();
              controller.paste(
                '${details.data.paths.map(shellQuote).join(' ')} ',
              );
            },
            builder: (context, _, _) => grid,
          ),
          // The menu's anchor is a point at the grid's left corner (the
          // press's coordinates are left-based), not the grid: a press
          // anywhere in the terminal is outside the menu, so it closes it
          // (and does nothing else).
          Positioned(
            left: 0,
            top: 0,
            child: MenuAnchor(
              controller: menu,
              consumeOutsideTap: true,
              onClose: () {
                final position = reopenAt.value;
                reopenAt.value = null;
                if (position == null) {
                  focusNode.requestFocus();
                  return;
                }
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted) {
                    menuLink.value = linkAt(position);
                    menu.open(position: position);
                  }
                });
              },
              menuChildren: [
                if (menuLink.value case final link?) ...[
                  item(l10n.openLink, MdiIcons.openInNew, () => openLink(link)),
                  item(
                    l10n.copyLink,
                    MdiIcons.linkVariant,
                    () => unawaited(
                      Clipboard.setData(ClipboardData(text: link.uri)),
                    ),
                  ),
                  const Divider(),
                ],
                item(
                  material.copyButtonLabel,
                  MdiIcons.contentCopy,
                  controller.screen.hasSelection
                      ? () => unawaited(copy())
                      : null,
                  const SingleActivator(
                    LogicalKeyboardKey.keyC,
                    control: true,
                    shift: true,
                  ),
                ),
                item(
                  material.pasteButtonLabel,
                  MdiIcons.contentPaste,
                  () => unawaited(paste()),
                  const SingleActivator(
                    LogicalKeyboardKey.keyV,
                    control: true,
                    shift: true,
                  ),
                ),
                item(
                  material.selectAllButtonLabel,
                  MdiIcons.selectAll,
                  () => controller.select('all', 0, 0),
                  const SingleActivator(
                    LogicalKeyboardKey.keyA,
                    control: true,
                    shift: true,
                  ),
                ),
                item(
                  l10n.terminalFind,
                  MdiIcons.magnify,
                  () => searching.value = true,
                  const SingleActivator(
                    LogicalKeyboardKey.keyF,
                    control: true,
                    shift: true,
                  ),
                ),
              ],
              child: const SizedBox.shrink(),
            ),
          ),
          if (searching.value)
            PositionedDirectional(
              top: 8,
              end: 16,
              child: _TerminalSearchBar(
                controller: controller,
                onClose: () {
                  searching.value = false;
                  unawaited(controller.search('', backwards: true));
                  focusNode.requestFocus();
                },
              ),
            ),
          Positioned.fill(
            child: _CloseConfirmation(
              windowId: windowId,
              controller: controller,
              onCancel: focusNode.requestFocus,
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens [uri] with the user's default handler, as `xdg-open` (or `gio
/// open`) does: a web page in the browser, a file in its application.
Future<void> openTerminalLink(String uri) async {
  for (final (executable, arguments) in [
    ('xdg-open', [uri]),
    ('gio', ['open', uri]),
  ]) {
    try {
      await Process.start(
        executable,
        arguments,
        mode: ProcessStartMode.detached,
      );
      return;
    } on ProcessException {
      continue;
    }
  }
}

/// [path] as one word for the shell: as is when it is made of safe
/// characters, else in single quotes.
String shellQuote(String path) {
  if (path.isNotEmpty && RegExp(r'^[A-Za-z0-9_./+:@%=,-]+$').hasMatch(path)) {
    return path;
  }
  return "'${path.replaceAll("'", r"'\''")}'";
}

/// What a pointer press started.
enum _Drag { none, select, report }

/// The link under the cell ([column], [row]) of [screen], if any.
TerminalLink? terminalLinkAt(TerminalScreen screen, int row, int column) {
  final text = screen.lineText(row);
  if (text.isEmpty) {
    return null;
  }
  return linkAt(text, row, column);
}

/// Finds text in the terminal: each search goes on from the match shown,
/// towards the top (`Enter`, the up arrow) or the bottom (`Shift+Enter`, the
/// down arrow).
class _TerminalSearchBar extends HookWidget {
  const _TerminalSearchBar({required this.controller, required this.onClose});

  final TerminalController controller;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final text = useTextEditingController();
    final focus = useFocusNode();
    final found = useState<bool?>(null);
    useEffect(() {
      focus.requestFocus();
      return null;
    }, const []);

    Future<void> search({required bool backwards}) async {
      if (text.text.isEmpty) {
        found.value = null;
        return;
      }
      found.value = await controller.search(text.text, backwards: backwards);
    }

    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 3,
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
        child: SizedBox(
          width: 320,
          height: 44,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): onClose,
              const SingleActivator(
                LogicalKeyboardKey.enter,
                shift: true,
              ): () =>
                  unawaited(search(backwards: false)),
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  unawaited(search(backwards: false)),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  unawaited(search(backwards: true)),
            },
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: text,
                    focusNode: focus,
                    decoration: InputDecoration(
                      hintText: l10n.terminalFind,
                      border: InputBorder.none,
                      isDense: true,
                    ),
                    onChanged: (_) => unawaited(search(backwards: true)),
                    onSubmitted: (_) {
                      focus.requestFocus();
                      unawaited(search(backwards: true));
                    },
                  ),
                ),
                if (found.value == false)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 4),
                    child: Text(
                      l10n.terminalNoMatch,
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: scheme.error),
                    ),
                  ),
                IconButton(
                  tooltip: l10n.previous,
                  icon: const ShellIcon(MdiIcons.chevronUp),
                  onPressed: () => unawaited(search(backwards: true)),
                ),
                IconButton(
                  tooltip: l10n.next,
                  icon: const ShellIcon(MdiIcons.chevronDown),
                  onPressed: () => unawaited(search(backwards: false)),
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  icon: const ShellIcon(MdiIcons.close),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks before closing a terminal whose shell runs a program, as a client
/// with unsaved changes does.
class _CloseConfirmation extends ConsumerWidget {
  const _CloseConfirmation({
    required this.windowId,
    required this.controller,
    required this.onCancel,
  });

  final ApplicationTileId windowId;
  final TerminalController controller;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ValueListenableBuilder<String?>(
        valueListenable: controller.closeConfirmation,
        builder: (context, process, _) {
          if (process == null) {
            return const SizedBox.shrink();
          }
          final l10n = context.l10n;
          final theme = Theme.of(context);
          void cancel() {
            controller.closeConfirmation.value = null;
            onCancel();
          }

          return ColoredBox(
            color: theme.colorScheme.scrim.withValues(alpha: 0.32),
            child: Center(
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): cancel,
                },
                child: Material(
                  elevation: 6,
                  color: theme.colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(28),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.terminalProcessRunning(process),
                            style: theme.textTheme.titleLarge,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            l10n.terminalCloseEndsIt,
                            style: theme.textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 24),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton(
                                autofocus: true,
                                onPressed: cancel,
                                child: Text(
                                  MaterialLocalizations.of(
                                    context,
                                  ).cancelButtonLabel,
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: () => ref
                                    .read(
                                      applicationTileStateProvider(
                                        windowId,
                                      ).notifier,
                                    )
                                    .confirmNativeClose(),
                                child: Text(l10n.terminalCloseAnyway),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
}
