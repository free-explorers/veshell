import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_bookmark.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_top_sites.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/provider/browser_top_sites.dart';
import 'package:shell/browser_app/widget/browser_app.dart';
import 'package:shell/browser_app/widget/browser_placeholder.dart';
import 'package:shell/browser_app/widget/browser_site_icon.dart';
import 'package:shell/browser_app/widget/search_engine_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// A new Web page, full tile (see `docs/specifications/browser.md`): the Web
/// application's own screen while the tile has no address. The bookmarks at
/// the top left (after the button managing them), the private switch at the
/// top right, the search box in the middle, with the search engine's menu,
/// and the top sites below it; the search box has the keyboard while the
/// tile does. A page to resume is on the placeholder's card instead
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
    final managingBookmarks = useState(false);
    useEffect(() {
      if (takesInput &&
          !managingBookmarks.value &&
          isFocused &&
          !searchFocus.hasFocus) {
        searchFocus.requestFocus();
      }
      return null;
    }, [isFocused, managingBookmarks.value]);

    return managingBookmarks.value
        ? _BookmarksPage(onClose: () => managingBookmarks.value = false)
        : _NewPage(
            windowId: windowId,
            state: state,
            searchFocus: searchFocus,
            onManageBookmarks: () => managingBookmarks.value = true,
          );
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
    required this.onManageBookmarks,
  });

  final ApplicationTileId windowId;
  final BrowserNativeState state;
  final FocusNode searchFocus;
  final VoidCallback onManageBookmarks;

  static const _topSitesHeight = 112.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bookmarks = ref.watch(browserBookmarksProvider);
    final topSites = ref.watch(browserTopSitesProvider);
    // A private page's sites would not count: none is offered.
    final showsSites = topSites.isNotEmpty && !state.private;

    void go(String text) {
      final url = browserUrlFor(
        text,
        engine: ref.read(browserSearchEngineProvider),
      );
      if (url.isEmpty) {
        return;
      }
      _setState(ref, windowId, state.copyWith(url: url, title: ''));
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              Expanded(
                child: _Bookmarks(
                  bookmarks: bookmarks,
                  onOpen: (bookmark) => go(bookmark.url),
                  onManage: onManageBookmarks,
                ),
              ),
              BrowserPrivateToggle(
                private: state.private,
                onChanged: (private) {
                  _setState(ref, windowId, state.copyWith(private: private));
                  searchFocus.requestFocus();
                },
              ),
            ],
          ),
        ),
        // The search box sits high, about three quarters up the free room,
        // where the eye goes first; the top sites below it.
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
                leading: _SearchEngineMenu(onPicked: searchFocus.requestFocus),
                onSubmitted: go,
              ),
              // A private page's sites would not count: none is
              // offered, nor the hint that it was noted.
              if (showsSites) ...[
                const SizedBox(height: 24),
                _TopSites(sites: topSites, onOpen: go),
              ],
            ],
          ),
        ),
        const Spacer(flex: 3),
      ],
    );
  }
}

/// The search engine in use, at the start of the search box; picks another.
class _SearchEngineMenu extends ConsumerWidget {
  const _SearchEngineMenu({required this.onPicked});

  /// After an engine was picked (or the menu dismissed): the search box takes
  /// the keyboard back.
  final VoidCallback onPicked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(browserSearchEngineProvider);
    return MenuAnchor(
      consumeOutsideTap: true,
      onClose: onPicked,
      menuChildren: [
        for (final engine in BrowserSearchEngine.values)
          MenuItemButton(
            leadingIcon: SearchEngineIcon(engine: engine),
            trailingIcon: engine == current
                ? const ShellIcon(MdiIcons.check, size: 18)
                : null,
            onPressed: () => setBrowserSearchEngine(ref, engine),
            child: Text(engine.label),
          ),
      ],
      builder: (context, controller, _) => Padding(
        padding: const EdgeInsetsDirectional.only(start: 8, end: 4),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          canRequestFocus: false,
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: Tooltip(
            message: context.l10n.browserSearchEngine,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SearchEngineIcon(engine: current),
                  const ShellIcon(MdiIcons.menuDown, size: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The pages kept for later.
class _Bookmarks extends ConsumerWidget {
  const _Bookmarks({
    required this.bookmarks,
    required this.onOpen,
    required this.onManage,
  });

  final List<BrowserBookmark> bookmarks;
  final ValueChanged<BrowserBookmark> onOpen;

  /// The bookmarks' button: their page, in the card.
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      // Named while there is none yet: alone, the icon says little.
      if (bookmarks.isEmpty)
        TextButton.icon(
          onPressed: onManage,
          icon: const ShellIcon(MdiIcons.bookmarkOutline),
          label: Text(context.l10n.browserBookmarks),
        )
      else
        IconButton(
          tooltip: context.l10n.browserBookmarks,
          onPressed: onManage,
          icon: const ShellIcon(MdiIcons.bookmarkOutline),
        ),
      for (final bookmark in bookmarks)
        ActionChip(
          avatar: BrowserFavicon(
            path: _bookmarkFavicon(ref, bookmark),
            size: 18,
          ),
          label: Text(
            bookmark.title.isNotEmpty
                ? bookmark.title
                : browserDisplayUrl(bookmark.url),
            overflow: TextOverflow.ellipsis,
          ),
          tooltip: bookmark.url,
          onPressed: () => onOpen(bookmark),
        ),
    ],
  );
}

/// [bookmark]'s icon, else its site's as last visited.
String _bookmarkFavicon(WidgetRef ref, BrowserBookmark bookmark) =>
    bookmark.favicon.isNotEmpty
    ? bookmark.favicon
    : ref.watch(
            browserTopSitesStateProvider.select(
              (sites) => sites.siteOf(bookmark.url)?.favicon,
            ),
          ) ??
          '';

/// The bookmarks, in the card in place of the new page: open one, reorder
/// them, remove one, add one. Escape or the back button goes back.
class _BookmarksPage extends HookConsumerWidget {
  const _BookmarksPage({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bookmarks = ref.watch(browserBookmarksProvider);
    final address = useTextEditingController();
    final title = useTextEditingController();
    final addressFocus = useFocusNode(debugLabel: 'bookmark address');
    useEffect(() {
      // After the frame: the search box it replaces still has the keyboard
      // while this page is built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          addressFocus.requestFocus();
        }
      });
      return null;
    }, const []);
    final theme = Theme.of(context);

    void add() {
      final url = browserUrlFor(
        address.text,
        engine: ref.read(browserSearchEngineProvider),
      );
      if (url.isEmpty) {
        return;
      }
      final site = ref.read(browserTopSitesStateProvider).siteOf(url);
      setBrowserBookmarks(ref, [
        ...bookmarks.where((bookmark) => bookmark.url != url),
        BrowserBookmark(
          url: url,
          title: title.text.trim(),
          favicon: site?.favicon ?? '',
        ),
      ]);
      address.clear();
      title.clear();
      addressFocus.requestFocus();
    }

    // Enter is the fields', not the card's; Escape goes back.
    Widget field(
      TextEditingController controller,
      String hint, {
      FocusNode? focusNode,
    }) => Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.enter):
            DoNothingAndStopPropagationTextIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter):
            DoNothingAndStopPropagationTextIntent(),
      },
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onSubmitted: (_) => add(),
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          filled: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(24),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: 8,
              children: [
                IconButton(
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: onClose,
                  icon: const ShellIcon(MdiIcons.arrowLeft),
                ),
                Text(
                  context.l10n.browserBookmarks,
                  style: theme.textTheme.titleLarge,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: bookmarks.isEmpty
                  ? Center(
                      child: Text(
                        context.l10n.browserNoBookmarks,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      itemCount: bookmarks.length,
                      onReorderItem: (from, to) {
                        final reordered = [...bookmarks];
                        final moved = reordered.removeAt(from);
                        reordered.insert(to, moved);
                        setBrowserBookmarks(ref, reordered);
                      },
                      itemBuilder: (context, index) {
                        final bookmark = bookmarks[index];
                        return ListTile(
                          key: ValueKey(bookmark.url),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          leading: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 12,
                            children: [
                              ReorderableDragStartListener(
                                index: index,
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.grab,
                                  child: ShellIcon(
                                    MdiIcons.dragVertical,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              BrowserFavicon(
                                path: _bookmarkFavicon(ref, bookmark),
                                size: 24,
                              ),
                            ],
                          ),
                          title: Text(
                            bookmark.title.isNotEmpty
                                ? bookmark.title
                                : browserDisplayUrl(bookmark.url),
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            bookmark.url,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: IconButton(
                            tooltip: context.l10n.delete,
                            onPressed: () => setBrowserBookmarks(ref, [
                              for (final other in bookmarks)
                                if (other.url != bookmark.url) other,
                            ]),
                            icon: const ShellIcon(MdiIcons.close),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: 12),
            Row(
              spacing: 8,
              children: [
                Expanded(
                  flex: 3,
                  child: field(
                    address,
                    context.l10n.browserBookmarkAddress,
                    focusNode: addressFocus,
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: field(title, context.l10n.browserBookmarkTitle),
                ),
                FilledButton.icon(
                  onPressed: add,
                  icon: const ShellIcon(MdiIcons.bookmarkPlusOutline),
                  label: Text(context.l10n.add),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The sites visited most, below a new page's search box: one opens on a
/// click; × (on hover) forgets it.
class _TopSites extends StatelessWidget {
  const _TopSites({required this.sites, required this.onOpen});

  final List<BrowserSite> sites;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: _NewPage._topSitesHeight - 24,
    child: Wrap(
      alignment: WrapAlignment.center,
      clipBehavior: Clip.hardEdge,
      spacing: 4,
      children: [
        for (final site in sites)
          _TopSite(site: site, onOpen: () => onOpen(site.url)),
      ],
    ),
  );
}

class _TopSite extends HookConsumerWidget {
  const _TopSite({required this.site, required this.onOpen});

  final BrowserSite site;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hovered = useState(false);
    final theme = Theme.of(context);
    return MouseRegion(
      onEnter: (_) => hovered.value = true,
      onExit: (_) => hovered.value = false,
      child: Tooltip(
        message: site.url,
        waitDuration: const Duration(milliseconds: 600),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          canRequestFocus: false,
          onTap: onOpen,
          child: SizedBox(
            width: 96,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: BrowserSiteIcon(
                          icon: site.icon,
                          favicon: site.favicon,
                          size: 24,
                          largeSize: 32,
                        ),
                      ),
                      if (hovered.value)
                        Positioned(
                          top: -6,
                          right: -6,
                          child: Tooltip(
                            message: context.l10n.browserForgetSite,
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              canRequestFocus: false,
                              onTap: () => ref
                                  .read(browserTopSitesStateProvider.notifier)
                                  .forget(site.origin),
                              child: Container(
                                padding: const EdgeInsets.all(2),
                                decoration: BoxDecoration(
                                  color:
                                      theme.colorScheme.surfaceContainerHighest,
                                  shape: BoxShape.circle,
                                ),
                                child: const ShellIcon(
                                  MdiIcons.close,
                                  size: 14,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    site.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
