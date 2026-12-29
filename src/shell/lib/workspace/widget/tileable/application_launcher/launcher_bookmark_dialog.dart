import 'dart:io';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/browser_app/model/browser_bookmark.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/provider/browser_visited_pages.dart';
import 'package:shell/file_explorer/provider/gtk_bookmarks.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/launcher/model/launcher_item.dart';
import 'package:shell/shared/widget/form/form_actions.dart';

/// Removes [bookmark] from where it is kept.
Future<void> removeLauncherBookmark(
  WidgetRef ref,
  LauncherBookmark bookmark,
) async {
  switch (bookmark) {
    case LauncherSite(:final bookmark):
      setBrowserBookmarks(ref, [
        for (final other in ref.read(browserBookmarksProvider))
          if (other.url != bookmark.url) other,
      ]);
    case LauncherFolder(:final place):
      await ref.read(gtkBookmarksProvider.notifier).remove(place.path);
  }
}

/// Adds a bookmark to the launcher, an address or a folder, or renames
/// [bookmark] when given.
class LauncherBookmarkDialog extends HookConsumerWidget {
  const LauncherBookmarkDialog({this.bookmark, super.key});

  final LauncherBookmark? bookmark;

  static const _width = 400.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final bookmark = this.bookmark;
    final target = useTextEditingController();
    final title = useTextEditingController(text: bookmark?.name);
    final error = useState<String?>(null);
    useEffect(() {
      // Typing replaces the name there is.
      title.selection = TextSelection(
        baseOffset: 0,
        extentOffset: title.text.length,
      );
      return null;
    }, const []);

    void rename(LauncherBookmark bookmark) {
      final name = title.text.trim();
      switch (bookmark) {
        case LauncherSite(:final bookmark):
          setBrowserBookmarks(ref, [
            for (final other in ref.read(browserBookmarksProvider))
              other.url == bookmark.url ? other.renamed(name) : other,
          ]);
        case LauncherFolder(:final place):
          ref.read(gtkBookmarksProvider.notifier).set(place.path, label: name);
      }
      Navigator.of(context).pop();
    }

    void add() {
      final text = target.text.trim();
      if (text.isEmpty) {
        return;
      }
      if (text.startsWith('/') || text.startsWith('~')) {
        final path = _folderPath(text);
        if (!FileSystemEntity.isDirectorySync(path)) {
          error.value = l10n.launcherNoSuchFolder;
          return;
        }
        ref.read(gtkBookmarksProvider.notifier).set(path, label: title.text);
        Navigator.of(context).pop();
        return;
      }
      final url = browserAddressFor(text);
      if (url == null) {
        error.value = l10n.launcherNotABookmark;
        return;
      }
      final icons = ref.read(browserVisitedPagesStateProvider).iconsOf(url);
      final key = browserPageKey(url) ?? url;
      setBrowserBookmarks(ref, [
        for (final other in ref.read(browserBookmarksProvider))
          if ((browserPageKey(other.url) ?? other.url) != key) other,
        BrowserBookmark(
          url: url,
          title: title.text.trim(),
          favicon: icons.favicon,
          icon: icons.icon,
        ),
      ]);
      Navigator.of(context).pop();
    }

    void submit() => bookmark == null ? add() : rename(bookmark);

    return AlertDialog(
      title: Text(
        bookmark == null
            ? l10n.launcherAddBookmark
            : l10n.launcherRenameBookmark,
      ),
      content: SizedBox(
        width: _width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (bookmark == null)
              TextField(
                controller: target,
                autofocus: true,
                autocorrect: false,
                keyboardType: TextInputType.url,
                onChanged: (_) => error.value = null,
                onSubmitted: (_) => submit(),
                // The field keeps the keyboard when what it has is refused.
                onEditingComplete: () {},
                decoration: InputDecoration(
                  labelText: l10n.launcherBookmarkTarget,
                  hintText: l10n.launcherBookmarkTargetHint,
                  errorText: error.value,
                ),
              ),
            TextField(
              controller: title,
              autofocus: bookmark != null,
              onSubmitted: (_) => submit(),
              onEditingComplete: () {},
              decoration: InputDecoration(labelText: l10n.browserBookmarkTitle),
            ),
            const SizedBox(height: 4),
            FormActions(
              label: bookmark == null ? l10n.add : l10n.rename,
              onPressed: submit,
              secondary: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l10n.cancel),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The folder typed as [text]: `~` is the home directory.
String _folderPath(String text) {
  final home = Platform.environment['HOME'] ?? '/';
  return p.normalize(
    text == '~' || text.startsWith('~/') ? '$home${text.substring(1)}' : text,
  );
}
