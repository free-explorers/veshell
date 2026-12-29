import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/widget/browser_app.dart';
import 'package:shell/browser_app/widget/browser_placeholder.dart';
import 'package:shell/browser_app/widget/search_engine_menu.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// A new Web page, full tile (see `docs/specifications/browser.md`): the Web
/// application's own screen while the tile has no address. The private switch
/// at the top right, the search box in the middle, with the search engine's
/// menu; the search box has the keyboard while the tile does. The bookmarks
/// and the pages visited are the launcher's. A page to resume is on the placeholder's card instead
/// ([BrowserPageIcon], [BrowserAddressInput], [BrowserPrivateToggle]).
class BrowserNewPage extends HookConsumerWidget {
  const BrowserNewPage({
    required this.windowId,
    required this.state,
    required this.isFocused,
    required this.takesInput,
    super.key,
  });

  final ApplicationTileId windowId;
  final BrowserNativeState state;

  /// Whether the tile has the keyboard (or is drawn as if it had).
  final bool isFocused;

  /// False for a copy drawn elsewhere (the tile's face), which takes no
  /// input.
  final bool takesInput;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final searchFocus = useFocusNode(debugLabel: 'browser placeholder search');
    useEffect(() {
      if (takesInput && isFocused && !searchFocus.hasFocus) {
        searchFocus.requestFocus();
      }
      return null;
    }, [isFocused]);

    return _NewPage(windowId: windowId, state: state, searchFocus: searchFocus);
  }
}

void _setState(
  WidgetRef ref,
  ApplicationTileId windowId,
  BrowserNativeState state,
) => ref
    .read(applicationTileStateProvider(windowId).notifier)
    .updateNativeState(state);

/// A new page: where to go.
class _NewPage extends ConsumerWidget {
  const _NewPage({
    required this.windowId,
    required this.state,
    required this.searchFocus,
  });

  final ApplicationTileId windowId;
  final BrowserNativeState state;
  final FocusNode searchFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void go(String text) => browserGo(ref, windowId, text);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(24),
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: BrowserPrivateToggle(
              private: state.private,
              onChanged: (private) {
                _setState(ref, windowId, state.copyWith(private: private));
                searchFocus.requestFocus();
              },
            ),
          ),
        ),
        // The search box sits high, about three quarters up the free room,
        // where the eye goes first.
        const Spacer(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // What private means, above the search box, while the
              // page is.
              AnimatedOpacity(
                duration: const Duration(milliseconds: 250),
                opacity: state.private ? 1 : 0,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child: Text(
                    context.l10n.browserPrivateDescription,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              BrowserAddressField(
                initialText: '',
                focusNode: searchFocus,
                flat: true,
                leading: SearchEngineMenu(onClosed: searchFocus.requestFocus),
                onSubmitted: go,
              ),
            ],
          ),
        ),
        const Spacer(flex: 3),
      ],
    );
  }
}
