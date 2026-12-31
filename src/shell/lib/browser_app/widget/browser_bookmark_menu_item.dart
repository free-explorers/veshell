import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_bookmark.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/settings/provider/settings_properties.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// The Web tile [windowId]'s tab menu entry keeping its page as a bookmark,
/// or removing it when it is one already; nothing on a new page.
class BrowserBookmarkMenuItem extends ConsumerWidget {
  const BrowserBookmarkMenuItem({required this.windowId, super.key});

  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(
      applicationTileStateProvider(
        windowId,
      ).select((window) => window.native?.state),
    );
    if (state is! BrowserNativeState) {
      return const SizedBox.shrink();
    }
    // The open page's own address and title, else the saved ones.
    final page = ref.watch(browserPageStateProvider(windowId));
    final open = page != null && page.uri.isNotEmpty;
    final url = open ? page.uri : state.url;
    if (url.isEmpty) {
      return const SizedBox.shrink();
    }
    final title = open && page.title.isNotEmpty ? page.title : state.title;
    final favicon = open && page.favicon.isNotEmpty
        ? page.favicon
        : state.favicon;
    final icon = url == state.url ? state.icon : '';
    final bookmarks = ref.watch(browserBookmarksProvider);
    final isBookmarked = bookmarks.any((bookmark) => bookmark.isPageAt(url));
    // The menu closes, and this entry goes, before its action runs.
    final settings = ref.read(settingsPropertiesProvider.notifier);
    return MenuItemButton(
      leadingIcon: ShellIcon(
        isBookmarked ? MdiIcons.bookmarkRemoveOutline : MdiIcons.bookmarkPlus,
      ),
      onPressed: () => saveBrowserBookmarks(settings, [
        for (final bookmark in bookmarks)
          if (!bookmark.isPageAt(url)) bookmark,
        if (!isBookmarked)
          BrowserBookmark(url: url, title: title, favicon: favicon, icon: icon),
      ]),
      child: Text(
        isBookmarked
            ? context.l10n.browserRemoveBookmark
            : context.l10n.browserBookmarkPage,
      ),
    );
  }
}
