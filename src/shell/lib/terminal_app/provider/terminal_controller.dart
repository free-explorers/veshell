import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/terminal_app/model/terminal_palette.dart';
import 'package:shell/terminal_app/model/terminal_screen.dart';
import 'package:shell/terminal_app/model/terminal_state.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

part 'terminal_controller.g.dart';

/// The compositor's side of the terminals: requests go on the platform
/// channel (`terminal_*`), its events come on `veshell/terminal` and the
/// screens, as bytes, on `veshell/terminal_screen`, to the controller of the
/// tile they name.
class TerminalChannel {
  TerminalChannel() {
    _events.setMethodCallHandler((call) async {
      final arguments = (call.arguments as Map).cast<String, dynamic>();
      _controllers[arguments['id']]?._handle(call.method, arguments);
    });
    _screens.setMessageHandler((message) async {
      if (message != null) {
        _controllers[TerminalScreen.updateId(message)]?._update(message);
      }
      return null;
    });
  }

  static const _events = MethodChannel('veshell/terminal', JSONMethodCodec());
  static const _screens = BasicMessageChannel<ByteData?>(
    'veshell/terminal_screen',
    BinaryCodec(),
  );
  static const _requests = MethodChannel('platform', JSONMethodCodec());

  final _controllers = <String, TerminalController>{};
  String? _focused;
  TerminalPalette? _palette;

  Future<Object?> request(String method, Map<String, Object?> arguments) =>
      _requests.invokeMethod<Object?>('terminal_$method', arguments);

  /// The keyboard goes to the terminal [id], or leaves the terminal [id].
  void focus(String id, {required bool focused}) {
    if (focused) {
      _focused = id;
      unawaited(request('focus', {'id': id}));
    } else if (_focused == id) {
      _focused = null;
      unawaited(request('focus', {'id': null}));
    }
  }

  /// The terminals are drawn in [palette].
  void setPalette(TerminalPalette palette) {
    if (_palette == palette) {
      return;
    }
    _palette = palette;
    unawaited(request('palette', {'palette': palette.toJson()}));
  }

  void dispose() {
    _events.setMethodCallHandler(null);
    _screens.setMessageHandler(null);
  }
}

/// The channel to the compositor's terminals.
@Riverpod(keepAlive: true)
TerminalChannel terminalChannel(Ref ref) {
  final channel = TerminalChannel();
  ref.onDispose(channel.dispose);
  return channel;
}

/// Where a tile's terminal is in its life.
enum TerminalStatus { closed, opening, open }

/// The terminal of a Terminal tile: its screen as the compositor sends it,
/// and what the tile asks of it.
///
/// It lives as long as the tile, open or closed; its shell lives while the
/// tile is open ([ensureOpen] … [close]).
class TerminalController extends ChangeNotifier {
  TerminalController({
    required this.id,
    required this.channel,
    required this.onCwd,
    required this.onExited,
  }) {
    channel._controllers[id] = this;
  }

  /// The tile's uuid, which the compositor knows the terminal by.
  final String id;
  final TerminalChannel channel;

  /// The shell moved to another directory.
  final void Function(String cwd) onCwd;

  /// The shell ended on its own.
  final VoidCallback onExited;

  final screen = TerminalScreen();
  TerminalStatus status = TerminalStatus.closed;

  /// The title the application set, if any.
  final title = ValueNotifier<String?>(null);

  /// The program running in the foreground: none at the prompt.
  final foreground = ValueNotifier<String?>(null);

  /// A close is waiting for the user's word: the program it would end.
  final closeConfirmation = ValueNotifier<String?>(null);

  ({int columns, int rows, double cellWidth, double cellHeight})? _size;
  bool _disposed = false;

  /// Starts the shell, in [cwd], the saved content first with the line
  /// [restoredLabel] gives for its date; or resizes the running one. In a
  /// [private] tile, nothing of it is saved.
  Future<void> ensureOpen({
    required int columns,
    required int rows,
    required double cellWidth,
    required double cellHeight,
    required String cwd,
    required String Function(DateTime savedAt) restoredLabel,
    bool private = false,
  }) async {
    final size = (
      columns: columns,
      rows: rows,
      cellWidth: cellWidth,
      cellHeight: cellHeight,
    );
    if (status != TerminalStatus.closed) {
      if (_size != size) {
        _size = size;
        if (status == TerminalStatus.open) {
          _sendResize(size);
        }
      }
      return;
    }
    status = TerminalStatus.opening;
    _size = size;
    try {
      final savedAt = await channel.request('saved_at', {'id': id});
      final label = savedAt is int
          ? restoredLabel(DateTime.fromMillisecondsSinceEpoch(savedAt))
          : null;
      if (_disposed || status != TerminalStatus.opening) {
        return;
      }
      final current = _size ?? size;
      await channel.request('open', {
        'id': id,
        'cwd': cwd,
        'columns': current.columns,
        'rows': current.rows,
        'cellWidth': current.cellWidth,
        'cellHeight': current.cellHeight,
        'restoredLabel': label,
        'private': private,
      });
      if (_disposed) {
        return;
      }
      if (status != TerminalStatus.opening) {
        // Closed while it opened.
        unawaited(channel.request('close', {'id': id}));
        return;
      }
      status = TerminalStatus.open;
      // The size may have changed during the open.
      final latest = _size;
      if (latest != null && latest != current) {
        _sendResize(latest);
      }
      if (_focused) {
        channel.focus(id, focused: true);
      }
    } on PlatformException catch (error) {
      terminalLog.warning('Unable to open the terminal $id: $error');
      status = TerminalStatus.closed;
    }
  }

  /// Ends the shell, its content saved: the tile shows its placeholder.
  void close() {
    closeConfirmation.value = null;
    if (status == TerminalStatus.closed) {
      return;
    }
    final wasOpen = status == TerminalStatus.open;
    status = TerminalStatus.closed;
    channel.focus(id, focused: false);
    if (wasOpen) {
      unawaited(channel.request('close', {'id': id}));
    }
    title.value = null;
    foreground.value = null;
    screen.clear();
    notifyListeners();
  }

  /// Removes what the terminal saved, and saves nothing more of a running
  /// one.
  void makePrivate() => unawaited(channel.request('make_private', {'id': id}));

  /// Ends the shell and removes what it saved: the tile is gone.
  void forget() {
    status = TerminalStatus.closed;
    channel.focus(id, focused: false);
    unawaited(channel.request('forget', {'id': id}));
  }

  bool _focused = false;

  /// The tile's terminal has the keyboard, or no longer.
  void setFocused({required bool focused}) {
    _focused = focused;
    if (status == TerminalStatus.open) {
      channel.focus(id, focused: focused);
    }
  }

  /// The program the shell runs in the foreground now, asked to the
  /// compositor: none at the prompt.
  Future<String?> currentForeground() async {
    if (status != TerminalStatus.open) {
      return null;
    }
    try {
      return await channel.request('foreground', {'id': id}) as String?;
    } on PlatformException {
      return null;
    }
  }

  void paste(String text) {
    if (text.isNotEmpty) {
      unawaited(channel.request('paste', {'id': id, 'text': text}));
    }
  }

  /// The wheel turned [lines] notches (up when positive) over a cell.
  void scroll(int lines, int column, int row, {required bool shift}) =>
      unawaited(
        channel.request('scroll', {
          'id': id,
          'lines': lines,
          'column': column,
          'row': row,
          'shift': shift,
        }),
      );

  /// Scrolls by [pages] (up when positive), or to the bottom with 0.
  void scrollPages(int pages) =>
      unawaited(channel.request('scroll_pages', {'id': id, 'pages': pages}));

  /// Reports a mouse event to an application that asked for the mouse.
  void mouse(
    String kind,
    int? button,
    int column,
    int row, {
    bool shift = false,
    bool ctrl = false,
    bool alt = false,
  }) => unawaited(
    channel.request('mouse', {
      'id': id,
      'kind': kind,
      'button': button,
      'column': column,
      'row': row,
      'shift': shift,
      'ctrl': ctrl,
      'alt': alt,
    }),
  );

  /// Starts, extends or clears the selection at a cell of the view.
  void select(String action, int column, int row, {bool right = false}) =>
      unawaited(
        channel.request('select', {
          'id': id,
          'action': action,
          'column': column,
          'row': row,
          'right': right,
        }),
      );

  Future<String?> selectionText() async {
    try {
      return await channel.request('selection_text', {'id': id}) as String?;
    } on PlatformException {
      return null;
    }
  }

  /// Makes the selected text, if any, the primary selection: what a middle
  /// click pastes, here or in any application.
  void selectPrimary() =>
      unawaited(channel.request('select_primary', {'id': id}));

  /// Pastes the primary selection, whoever owns it.
  Future<void> pastePrimary() async {
    try {
      final text = await channel.request('primary_text', {'id': id});
      if (text is String && !_disposed) {
        paste(text);
      }
    } on PlatformException catch (error) {
      terminalLog.warning('Unable to read the primary selection: $error');
    }
  }

  /// Finds the next match of [pattern], towards the top when [backwards].
  Future<bool> search(String pattern, {required bool backwards}) async {
    try {
      final found = await channel.request('search', {
        'id': id,
        'pattern': pattern,
        'backwards': backwards,
      });
      return found == true;
    } on PlatformException {
      return false;
    }
  }

  void _update(ByteData message) {
    if (status == TerminalStatus.closed) {
      return;
    }
    screen.apply(message);
    notifyListeners();
  }

  void _handle(String method, Map<String, dynamic> arguments) {
    switch (method) {
      case 'title':
        title.value = arguments['title'] as String?;
      case 'cwd':
        onCwd(arguments['cwd'] as String);
      case 'foreground':
        foreground.value = arguments['process'] as String?;
      case 'clipboard':
        // The text an application stored in the clipboard (OSC 52).
        unawaited(
          Clipboard.setData(ClipboardData(text: arguments['text'] as String)),
        );
      case 'exited':
        onExited();
    }
  }

  void _sendResize(
    ({int columns, int rows, double cellWidth, double cellHeight}) size,
  ) {
    unawaited(
      channel.request('resize', {
        'id': id,
        'columns': size.columns,
        'rows': size.rows,
        'cellWidth': size.cellWidth,
        'cellHeight': size.cellHeight,
      }),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    if (channel._controllers[id] == this) {
      channel._controllers.remove(id);
    }
    title.dispose();
    foreground.dispose();
    closeConfirmation.dispose();
    super.dispose();
  }
}

/// The terminal of the Terminal tile [windowId].
///
/// Kept with the tile, whatever shows it (the tile, its face during a grab):
/// the tile's state starts and ends its shell.
@Riverpod(keepAlive: true)
TerminalController terminalController(Ref ref, ApplicationTileId windowId) {
  final controller = TerminalController(
    id: windowId.uuid,
    channel: ref.watch(terminalChannelProvider),
    onCwd: (cwd) => ref
        .applicationTileNotifier(windowId)
        .updateNativeState(TerminalNativeState(cwd: cwd)),
    // The shell ended: the tile goes back to its placeholder, as a window
    // closing on its own does.
    onExited: () => ref.applicationTileNotifier(windowId).closeWindow(),
  );
  ref.onDispose(controller.dispose);
  return controller;
}

/// What the tab of the open Terminal tile [windowId] reads: the title the
/// application set, else the program running in the foreground; none at a
/// prompt that set no title, where the tile's own title (its directory)
/// stands.
@riverpod
String? terminalTitle(Ref ref, ApplicationTileId windowId) {
  final controller = ref.watch(terminalControllerProvider(windowId));
  void changed() => ref.invalidateSelf();
  controller.title.addListener(changed);
  controller.foreground.addListener(changed);
  ref.onDispose(() {
    controller.title.removeListener(changed);
    controller.foreground.removeListener(changed);
  });
  final title = controller.title.value?.trim();
  return (title == null || title.isEmpty) ? controller.foreground.value : title;
}
