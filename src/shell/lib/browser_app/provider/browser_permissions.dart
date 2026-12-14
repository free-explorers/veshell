import 'package:hooks_riverpod/experimental/persist.dart';
import 'package:riverpod_annotation/experimental/json_persist.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';
import 'package:shell/browser_app/model/browser_permissions.serializable.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';

part 'browser_permissions.g.dart';

/// What the user answered, for good, to the sites that asked for a
/// permission. The helper has them too, for the pages that look before they
/// ask (`browserPageSettings`).
@Riverpod(keepAlive: true)
@JsonPersist()
class BrowserPermissions extends _$BrowserPermissions {
  String get persistKey => 'browser_permissions';

  @override
  BrowserSitePermissions build() {
    // Without the storage (a widget test), nothing is saved.
    final storage = ref.watch(persistentStorageStateProvider).value;
    if (storage != null) {
      persist(
        storage,
        key: persistKey,
        options: const StorageOptions(
          cacheTime: StorageCacheTime.unsafe_forever,
        ),
      );
    }
    return stateOrNull ?? const BrowserSitePermissions();
  }

  void remember(
    String origin,
    BrowserPermission permission, {
    required bool allowed,
  }) => state = state.withAnswer(origin, permission, allowed: allowed);

  /// [origin] has to ask again.
  void forget(String origin) => state = state.without(origin);
}
