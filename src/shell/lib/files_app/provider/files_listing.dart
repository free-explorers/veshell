import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/file_explorer/model/directory_path.dart';
import 'package:shell/file_explorer/model/file_entry.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/file_explorer/provider/directory_listing.dart';
import 'package:shell/file_explorer/provider/file_explorer_settings.dart';
import 'package:shell/file_explorer/provider/files_places.dart';
import 'package:shell/file_explorer/provider/filtered_entry_list.dart';

part 'files_listing.g.dart';

/// The entries of [directory], filtered and sorted by the view options.
AsyncValue<List<FileEntry>> sortedEntriesOf(
  WidgetRef ref,
  DirectoryPath directory,
) => ref.watch(filesSortedEntriesProvider(directory));

/// [sortedEntriesOf], sorted again only when the listing or the options
/// change: not on every build of the widgets showing it.
@riverpod
AsyncValue<List<FileEntry>> filesSortedEntries(
  Ref ref,
  DirectoryPath directory,
) {
  // The Places level lists the roots, in their order.
  if (directory.path == filesPlacesPath) {
    return AsyncValue.data([
      for (final place in ref.watch(filesPlacesLevelProvider))
        FileEntry(
          name: place.name,
          path: DirectoryPath(place.path),
          isDirectory: true,
          size: 0,
        ),
    ]);
  }
  // A volume being mounted has nothing to list yet.
  if (isFilesPseudoPath(directory.path)) {
    return const AsyncValue.loading();
  }
  final settings = ref.watch(fileExplorerSettingsProvider);
  return ref
      .watch(directoryListingProvider(directory))
      .whenData(
        (entries) => filterAndSortFileEntries(
          entries,
          filterText: '',
          settings: settings,
        ),
      );
}
