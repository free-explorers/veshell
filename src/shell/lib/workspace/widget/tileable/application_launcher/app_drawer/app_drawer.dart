import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_launch_history.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/launcher/provider/launcher_items.dart';
import 'package:shell/shared/util/selection.dart';
import 'package:shell/shared/widget/form/search_field.dart';
import 'package:shell/shortcut_manager/model/super_key.dart';
import 'package:shell/workspace/provider/launch_morphs.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/app_drawer/app_grid.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launch_morph.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launch_options_bar.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launcher_bookmark_dialog.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launcher_filter_bar.dart';
import 'package:shell/workspace/widget/tileable/application_launcher/launcher_results.dart';

/// Opens [item], from [origin] when known; completes once the launch has
/// taken over (its opening animation included).
typedef AppDrawerLaunchCallback =
    Future<void> Function(LauncherItem item, LaunchOrigin? origin);

/// The launcher's sections, where a launched item can come from.
enum _Section { frequent, list }

/// The widest the search field grows; past it a long empty bar reads as a
/// divider rather than a field.
const _maxSearchFieldWidth = 720.0;

/// The launcher's width from which the options fit beside the search field,
/// below it otherwise.
const _minWidthForOptionsBeside = 800.0;

/// Between the search field and its results.
const _resultsGap = 8.0;

/// The launcher's search field above the grid of applications, sites and
/// folders.
///
/// The most used items sit in a card of their own, one row that stays put
/// above the alphabetical grid. The search leaves both as they are: its
/// results open below the field, over them.
///
/// The keyboard stays in the search field. With an empty search, the arrows
/// move the selection in the grid and `Enter` opens the selected item (the
/// first one until the selection is moved; it is only drawn once an arrow was
/// pressed). With a search typed, `Up`/`Down` and `Enter` are the results',
/// `Ctrl+Enter` searches in Web and `Escape` closes the results. Launching
/// clears the search.
class AppDrawer extends HookConsumerWidget {
  const AppDrawer({
    required this.workspaceId,
    required this.onSelect,
    required this.searchFocusNode,
    super.key,
  });

  /// The workspace it launches into, whose options and filter it shows.
  final WorkspaceId workspaceId;

  final AppDrawerLaunchCallback onSelect;

  /// The launcher tile's search node.
  ///
  /// The tile owns the keyboard policy — it focuses this node from its scope's
  /// focus event — so the field never asks for the focus itself.
  final FocusNode searchFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final searchController = useTextEditingController();
    final searchText = useValueListenable(searchController).text;
    final query = searchText.trim();

    final filter = ref.watch(
      workspaceStateProvider(
        workspaceId,
      ).select((workspace) => workspace.launcherFilter),
    );
    final private = ref.watch(
      workspaceStateProvider(
        workspaceId,
      ).select((workspace) => workspace.launchOptions.private),
    );
    final items = ref.watch(launcherGridItemsProvider(filter));
    final frequentItems = ref.watch(launcherFrequentItemsProvider);

    final selection = useState(0);
    useValueChanged<Object, void>(filter, (_, _) {
      selection.value = 0;
    });
    // Whether an arrow key moved the selection since the last launch.
    final navigated = useState(false);
    final scrollController = useScrollController();

    // The results stay closed after Escape or a click outside, until the
    // search changes or is asked for again.
    final isSearching = useState(false);
    final resultSelection = useState(0);
    final results = ref.watch(
      launcherResultsProvider(query, withVisitedPages: !private),
    );
    final showsResults = isSearching.value && results.isNotEmpty;
    final resultIndex = results.isEmpty
        ? 0
        : resultSelection.value.clamp(0, results.length - 1);
    final resultOrigins = useRef(<int, LaunchOriginGetter>{})..value = {};
    final portal = useMemoized(OverlayPortalController.new);
    useEffect(() {
      // After the frame: a portal does not show during a build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && portal.isShowing != showsResults) {
          portal.toggle();
        }
      });
      return null;
    }, [showsResults]);

    // How to find where the item `Enter` launches sits (see
    // `AppEntry.launchTarget`); rebuilt with the grid, so cleared first.
    final launchTarget = useRef<LaunchOriginGetter?>(null)..value = null;
    // The item whose launch is morphing into its tile: it detached from the
    // section it was launched from, where a new one fades in at its place
    // (its copy in the other section stays). Read from the morphs, not kept
    // here: the tile takes the launcher's slot, which can rebuild the
    // launcher afresh.
    final reappearing = ref.watch(
      launchMorphsProvider.select(
        (morphs) => switch (morphs.values.lastOrNull) {
          final request? => (
            entry: (id: request.item.id, token: request),
            section: request.origin.section,
          ),
          null => null,
        },
      ),
    );
    AppEntryReappearance? reappearingIn(_Section section) =>
        reappearing != null && reappearing.section == section
        ? reappearing.entry
        : null;

    void focusSearch() {
      if (context.mounted) {
        searchFocusNode.requestFocus();
      }
    }

    Future<void> addBookmark() async {
      await showDialog<void>(
        context: context,
        builder: (_) => const LauncherBookmarkDialog(),
      );
      focusSearch();
    }

    final scrollView = LayoutBuilder(
      builder: (context, constraints) {
        // The margins shrink with the tile, so a narrow tile keeps its room
        // for the field and the grid.
        final margin = (constraints.biggest.shortestSide * 0.06).clamp(
          12.0,
          48.0,
        );
        final gridPadding = margin / 2;
        final columnCount = appGridColumnCount(
          constraints.maxWidth - 2 * margin - 2 * gridPadding,
        );

        // One row: the most used items are a shortcut, not a list.
        final frequentRow = frequentItems.take(columnCount).toList();
        // One selection runs over both cards, the row first, so the arrows
        // cross between them, up to the cell adding a bookmark.
        final entryList = [...frequentRow, ...items];
        final canAdd = filter.showsBookmarks;
        final cells = appGridCells([
          frequentRow.length,
          items.length + (canAdd ? 1 : 0),
        ], columnCount);

        // The list can shrink under the selection (an application removed), so
        // the index is clamped on use.
        final selectedIndex = cells.isEmpty
            ? null
            : selection.value.clamp(0, cells.length - 1);

        // Searching happens at the top: the field may have scrolled out of
        // view while browsing, but keeps the keyboard, so typing brings it
        // back.
        void scrollToTop() {
          if (scrollController.hasClients) {
            scrollController.jumpTo(0);
          }
        }

        void resetSearch() {
          searchController.clear();
          isSearching.value = false;
          selection.value = 0;
          navigated.value = false;
          scrollToTop();
        }

        void openResults() {
          resultSelection.value = 0;
          isSearching.value = true;
          scrollToTop();
        }

        Future<void> launch(
          LauncherItem item,
          LaunchOrigin? origin, {
          _Section? section,
        }) async {
          // As it is launched: the option may change meanwhile.
          final isPrivate = private;
          await onSelect(
            item,
            origin == null
                ? null
                : (
                    item: origin.item,
                    icon: origin.icon,
                    label: origin.label,
                    section: section,
                  ),
          );
          if (!context.mounted) {
            return;
          }
          // The rest is counted by its visit, once loaded. A private launch is
          // not counted.
          if (!isPrivate &&
              (item is LauncherApplication || item is LauncherBookmark)) {
            ref
                .read(appLaunchHistoryStateProvider.notifier)
                .recordLaunchOf(item.id);
          }
          // The launcher stays in the layout, so the next visit starts afresh.
          resetSearch();
        }

        void onLaunch(int index, LauncherItem item, LaunchOrigin? origin) =>
            unawaited(
              launch(
                item,
                origin,
                section: index < frequentRow.length
                    ? _Section.frequent
                    : _Section.list,
              ),
            );

        void launchResult(int index) => unawaited(
          launch(
            results[index],
            showsResults ? resultOrigins.value[index]?.call() : null,
          ),
        );

        void submit() {
          if (query.isNotEmpty) {
            if (showsResults) {
              launchResult(resultIndex);
            } else {
              openResults();
            }
          } else if (selectedIndex != null) {
            if (selectedIndex < entryList.length) {
              onLaunch(
                selectedIndex,
                entryList[selectedIndex],
                launchTarget.value?.call(),
              );
            } else {
              unawaited(addBookmark());
            }
          }
        }

        /// Moves the selection to [target] when there is one; returns whether
        /// the key was the launcher's (always, once a selection exists).
        bool moveTo(int? target) {
          navigated.value = true;
          if (target != null && target >= 0 && target < cells.length) {
            selection.value = target;
          }
          return true;
        }

        bool moveInResults(int by) {
          if (showsResults) {
            resultSelection.value = nextSelectionIndex(
              currentIndex: resultIndex,
              delta: by,
              length: results.length,
            );
          } else {
            openResults();
          }
          return true;
        }

        KeyEventResult handleKey(FocusNode node, KeyEvent event) {
          final keyboard = HardwareKeyboard.instance;
          if (event is KeyUpEvent ||
              keyboard.isShiftPressed ||
              keyboard.isAltPressed ||
              // The compositor may report Super as `superKey`, which
              // `isMetaPressed` misses: a Super+Arrow chord is the shell's.
              isSuperKeyPressed(keyboard)) {
            return KeyEventResult.ignored;
          }
          final key = event.logicalKey;
          if (keyboard.isControlPressed) {
            final isEnter =
                key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.numpadEnter;
            if (!isEnter || query.isEmpty) {
              return KeyEventResult.ignored;
            }
            if (event is KeyDownEvent) {
              launchResult(results.length - 1);
            }
            return KeyEventResult.handled;
          }
          final index = selectedIndex;
          final handled = switch (key) {
            LogicalKeyboardKey.escape when showsResults => () {
              isSearching.value = false;
              return true;
            }(),
            LogicalKeyboardKey.arrowDown when query.isNotEmpty => moveInResults(
              1,
            ),
            LogicalKeyboardKey.arrowUp when query.isNotEmpty => moveInResults(
              -1,
            ),
            // The rest moves the caret, or, in an empty search, the selection
            // in the grid.
            _ when searchText.isNotEmpty || index == null => false,
            LogicalKeyboardKey.arrowDown => moveTo(
              appGridMoveVertically(cells, index, 1),
            ),
            LogicalKeyboardKey.arrowUp => moveTo(
              appGridMoveVertically(cells, index, -1),
            ),
            LogicalKeyboardKey.arrowRight => moveTo(index + 1),
            LogicalKeyboardKey.arrowLeft => moveTo(index - 1),
            _ => false,
          };
          // A move blocked at the edge of the grid is still the launcher's
          // key: it must not fall through to the field (which would jump the
          // caret) or to the shell bindings.
          return handled ? KeyEventResult.handled : KeyEventResult.ignored;
        }

        // Drawn only once the keyboard is in use: before that, `Enter` still
        // takes the first item, but a highlight would read as a choice made
        // for the user.
        final shownIndex = navigated.value && !showsResults
            ? selectedIndex
            : null;
        final gridIndex = shownIndex == null
            ? null
            : shownIndex - frequentRow.length;

        final field = Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: handleKey,
          child: _AppDrawerTextField(
            controller: searchController,
            focusNode: searchFocusNode,
            onChanged: openResults,
            onTap: () {
              if (query.isNotEmpty && !showsResults) {
                openResults();
              }
            },
            onTapOutside: () => isSearching.value = false,
            onSubmitted: submit,
            onClear: () {
              resetSearch();
              searchFocusNode.requestFocus();
            },
          ),
        );

        // The whole tile scrolls: browsing is when the search and the most
        // used are not needed, so the grid gets the room.
        return CustomScrollView(
          controller: scrollController,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.all(margin),
              sliver: SliverMainAxisGroup(
                slivers: [
                  SliverToBoxAdapter(
                    child: _SearchRow(
                      width: constraints.maxWidth - 2 * margin,
                      options: LaunchOptionsBar(workspaceId: workspaceId),
                      field: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: _maxSearchFieldWidth,
                        ),
                        child: OverlayPortal.overlayChildLayoutBuilder(
                          controller: portal,
                          overlayChildBuilder: (context, layout) {
                            if (!showsResults) {
                              return const SizedBox.shrink();
                            }
                            final field = MatrixUtils.transformRect(
                              layout.childPaintTransform,
                              Offset.zero & layout.childSize,
                            );
                            final top = field.bottom + _resultsGap;
                            return Stack(
                              children: [
                                Positioned(
                                  left: field.left,
                                  top: top,
                                  width: field.width,
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight: math.max(
                                        0,
                                        layout.overlaySize.height -
                                            top -
                                            _resultsGap,
                                      ),
                                    ),
                                    child: LauncherResults(
                                      results: results,
                                      query: query,
                                      selectedIndex: resultIndex,
                                      origins: resultOrigins.value,
                                      onLaunch: (item, origin) =>
                                          unawaited(launch(item, origin)),
                                      onEngineMenuClosed: focusSearch,
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                          child: field,
                        ),
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(child: SizedBox(height: margin / 2)),
                  if (frequentRow.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: Card(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: EdgeInsetsDirectional.fromSTEB(
                                gridPadding + 8,
                                gridPadding,
                                gridPadding,
                                0,
                              ),
                              child: _SectionTitle(
                                context.l10n.launcherMostUsed,
                              ),
                            ),
                            AppRow(
                              items: frequentRow,
                              columnCount: columnCount,
                              selectedIndex:
                                  shownIndex != null &&
                                      shownIndex < frequentRow.length
                                  ? shownIndex
                                  : null,
                              padding: gridPadding,
                              launchTargetIndex: selectedIndex,
                              launchTarget: launchTarget,
                              reappearing: reappearingIn(_Section.frequent),
                              onLaunch: onLaunch,
                              onMenuClosed: focusSearch,
                            ),
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(child: SizedBox(height: margin / 2)),
                  ],
                  _CardSliver(
                    sliver: SliverMainAxisGroup(
                      slivers: [
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              gridPadding,
                              gridPadding,
                              gridPadding,
                              0,
                            ),
                            child: LauncherFilterBar(workspaceId: workspaceId),
                          ),
                        ),
                        AppGridSliver(
                          items: items.unlockView,
                          columnCount: columnCount,
                          selectedIndex: gridIndex != null && gridIndex >= 0
                              ? gridIndex
                              : null,
                          padding: gridPadding,
                          launchTargetIndex: selectedIndex == null
                              ? null
                              : selectedIndex - frequentRow.length,
                          launchTarget: launchTarget,
                          reappearing: reappearingIn(_Section.list),
                          onLaunch: (index, item, origin) => onLaunch(
                            frequentRow.length + index,
                            item,
                            origin,
                          ),
                          onAdd: canAdd ? () => unawaited(addBookmark()) : null,
                          onMenuClosed: focusSearch,
                        ),
                        // A short list still fills the tile.
                        _FillToBottom(bottomMargin: margin),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );

    // An overlay of its own: the results lie over the grid, and stay in the
    // tile as it moves aside.
    return Overlay.wrap(child: scrollView);
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.titleSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// The search [field] with the [options] beside it, or below it in a narrow
/// launcher.
class _SearchRow extends StatelessWidget {
  const _SearchRow({
    required this.width,
    required this.field,
    required this.options,
  });

  final double width;
  final Widget field;
  final Widget options;

  @override
  Widget build(BuildContext context) {
    // Always a flex around the field: resizing the tile must not take the
    // keyboard from it.
    final isBeside = width >= _minWidthForOptionsBeside;
    return Flex(
      direction: isBeside ? Axis.horizontal : Axis.vertical,
      crossAxisAlignment: isBeside
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      mainAxisSize: isBeside ? MainAxisSize.max : MainAxisSize.min,
      // The options end where the grid does, however wide the launcher.
      mainAxisAlignment: isBeside
          ? MainAxisAlignment.spaceBetween
          : MainAxisAlignment.start,
      children: [
        Flexible(flex: isBeside ? 1 : 0, child: field),
        SizedBox.square(dimension: isBeside ? 16 : 8),
        options,
      ],
    );
  }
}

/// Empty room down to [bottomMargin] above the bottom of the viewport, or
/// nothing once the content above already reaches it.
///
/// `SliverFillRemaining` does this for a viewport's own children, but not
/// nested in sliver groups (it ignores the trailing padding and asserts once
/// scrolled), so the room is measured from the scroll extent above instead.
class _FillToBottom extends StatelessWidget {
  const _FillToBottom({required this.bottomMargin});

  final double bottomMargin;

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constraints) => SliverToBoxAdapter(
        child: SizedBox(
          height: math.max(
            0,
            constraints.viewportMainAxisExtent -
                constraints.precedingScrollExtent -
                bottomMargin,
          ),
        ),
      ),
    );
  }
}

/// A [Card]'s surface (the theme's color and shape) behind a [sliver], so the
/// card can scroll with the page instead of holding a scroll view of its own.
class _CardSliver extends StatelessWidget {
  const _CardSliver({required this.sliver});

  final Widget sliver;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedSliver(
      decoration: ShapeDecoration(
        color: theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow,
        shape:
            theme.cardTheme.shape ??
            const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(12)),
            ),
      ),
      sliver: sliver,
    );
  }
}

class _AppDrawerTextField extends StatelessWidget {
  const _AppDrawerTextField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onTap,
    required this.onTapOutside,
    required this.onSubmitted,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onChanged;
  final VoidCallback onTap;

  /// Outside the field, the options and the results.
  final VoidCallback onTapOutside;
  final VoidCallback onSubmitted;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return SearchField(
      controller: controller,
      focusNode: focusNode,
      hintText: context.l10n.browserAddressHint,
      fillColor: Theme.of(context).colorScheme.surface,
      // The keyboard leaving and coming back (another screen or tile taking it
      // for a moment) must not leave the search selected, for the next key to
      // replace.
      selectAllOnFocus: false,
      onChanged: (_) => onChanged(),
      onTap: onTap,
      // Without unfocusing the field, which keeps the keyboard while the
      // launcher is used.
      onTapOutside: (_) => onTapOutside(),
      onSubmitted: (_) => onSubmitted(),
      // Without it `Enter` also unfocuses the field, taking the keyboard out
      // of the launcher (say, on a search matching nothing).
      onEditingComplete: () {},
      onClear: onClear,
    );
  }
}
