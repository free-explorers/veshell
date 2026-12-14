import 'dart:async';
import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/provider/browser_permissions.dart';
import 'package:shell/file_chooser/model/file_chooser_request/file_chooser_request.serializable.dart';
import 'package:shell/file_chooser/provider/file_chooser_request.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

part 'browser_asks.g.dart';

/// What the pages ask the user and wait for, oldest first. The tile draws its
/// own (`BrowserAsksLayer`).
///
/// Two kinds never wait here: a permission already settled for the site, and
/// the files to send or where to save one, which the file chooser asks for.
@Riverpod(keepAlive: true)
class BrowserAsks extends _$BrowserAsks {
  /// The file chooser's requests open for a page, by ask.
  final _choosers = <int, int>{};

  /// The files to save that wait for the file chooser, one at a time.
  final _saves = <BrowserAskedMessage>[];

  /// The folder the user last saved a file in.
  String? _saveFolder;

  @override
  IList<BrowserAskedMessage> build() {
    final subscription = ref.watch(browserEventsProvider).listen((event) {
      switch (event) {
        case final BrowserAskedMessage asked:
          _onAsked(asked);
        case BrowserAskWithdrawnMessage(:final id):
          _drop((asked) => asked.id == id);
          _saves.removeWhere((asked) => asked.id == id);
          if (_choosers.remove(id) case final token?) {
            ref.read(fileChooserRequestProvider.notifier).withdraw(token);
          }
        case BrowserPageChangedMessage(:final tileId, :final page)
            when page.hasCrashed:
          // It waits for nothing any more.
          _drop((asked) => asked.tileId == tileId);
        default:
          break;
      }
    });
    ref
      ..onDispose(subscription.cancel)
      ..listen(fileChooserRequestProvider, (_, request) {
        if (request == null && _saves.isNotEmpty) {
          // Once the one that ends is answered.
          scheduleMicrotask(_askNextSave);
        }
      });
    return const IListConst([]);
  }

  void _drop(bool Function(BrowserAskedMessage) test) =>
      state = state.removeWhere(test);

  void _onAsked(BrowserAskedMessage asked) {
    switch (asked.ask) {
      case BrowserPermissionAsk(:final permission)
          when !isPrivate(asked.tileId):
        final known = ref
            .read(browserPermissionsProvider)
            .answerFor(asked.origin, permission);
        if (known != null) {
          _send(asked.id, BrowserAnswer(accepted: known));
          return;
        }
      case final BrowserFilesAsk files:
        _chooseFiles(asked, files);
        return;
      case BrowserSaveAsk():
        _saves.add(asked);
        _askNextSave();
        return;
      default:
        break;
    }
    state = state.add(asked);
  }

  /// Whether the page of the tile [tileId] is private: nothing it is answered
  /// is remembered, nor looked up.
  bool isPrivate(String tileId) => switch (ref
      .read(applicationTileStateProvider(ApplicationTileId(tileId)))
      .native
      ?.state) {
    BrowserNativeState(:final private) => private,
    _ => false,
  };

  /// Asks where to save the next file, unless the file chooser is taken: a
  /// download waits rather than being dropped.
  void _askNextSave() {
    if (_saves.isEmpty || ref.read(fileChooserRequestProvider) != null) {
      return;
    }
    final asked = _saves.removeAt(0);
    final save = asked.ask as BrowserSaveAsk;
    final last = _saveFolder;
    _choosers[asked.id] = ref
        .read(fileChooserRequestProvider.notifier)
        .ask(
          metaWindowId: _windowOf(asked),
          appName: browserDisplayUrl(asked.origin),
          mode: FileChooserMode.save,
          name: save.name,
          folder: last != null && Directory(last).existsSync()
              ? last
              : save.folder,
          onDecision: (uris) {
            _choosers.remove(asked.id);
            final path = uris.isEmpty
                ? null
                : Uri.parse(uris.first).toFilePath();
            if (path != null && !isPrivate(asked.tileId)) {
              _saveFolder = p.dirname(path);
            }
            _send(
              asked.id,
              BrowserAnswer(accepted: path != null, files: [?path]),
            );
          },
        );
  }

  MetaWindowId? _windowOf(BrowserAskedMessage asked) => ref
      .read(applicationTileStateProvider(ApplicationTileId(asked.tileId)))
      .metaWindowId;

  void _chooseFiles(BrowserAskedMessage asked, BrowserFilesAsk files) {
    final filter = files.filter;
    _choosers[asked.id] = ref
        .read(fileChooserRequestProvider.notifier)
        .ask(
          metaWindowId: _windowOf(asked),
          appName: browserDisplayUrl(asked.origin),
          multiple: files.multiple,
          filters: [?filter],
          onDecision: (uris) {
            _choosers.remove(asked.id);
            _send(
              asked.id,
              BrowserAnswer(
                accepted: uris.isNotEmpty,
                files: [for (final uri in uris) Uri.parse(uri).toFilePath()],
              ),
            );
          },
        );
  }

  /// Answers [asked] once; what comes after is moot.
  void answer(
    BrowserAskedMessage asked,
    BrowserAnswer answer, {
    bool remember = false,
  }) {
    if (!state.contains(asked)) {
      return;
    }
    state = state.remove(asked);
    if (asked.ask case BrowserPermissionAsk(
      :final permission,
    ) when remember && !isPrivate(asked.tileId)) {
      ref
          .read(browserPermissionsProvider.notifier)
          .remember(asked.origin, permission, allowed: answer.accepted);
    }
    _send(asked.id, answer);
  }

  void _send(int id, BrowserAnswer answer) =>
      unawaited(BrowserPages.answer(id, answer));
}

/// What the page of Browser tile [windowId] asks.
@riverpod
IList<BrowserAskedMessage> browserAsksOf(Ref ref, ApplicationTileId windowId) =>
    ref
        .watch(browserAsksProvider)
        .where((asked) => asked.tileId == windowId.uuid)
        .toIList();
