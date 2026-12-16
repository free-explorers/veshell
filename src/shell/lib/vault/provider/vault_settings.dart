import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/settings/provider/settings_properties.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';

part 'vault_settings.g.dart';

const vaultProvidersPath = 'passwordManagers.providers';
const vaultShowBadgePath = 'passwordManagers.showBadge';
const vaultLockWithSessionPath = 'passwordManagers.lockWithSession';
const vaultIgnoredSitesPath = 'passwordManagers.ignoredSites';
const vaultKeePassDatabasePath = 'passwordManagers.keepass.database';
const vaultKeePassKeyFilePath = 'passwordManagers.keepass.keyFile';

/// The password managers the user turned on, by their provider's name.
@riverpod
List<String> enabledVaults(Ref ref) =>
    _strings(ref.watch(jsonValueByPathProvider(vaultProvidersPath)));

/// Whether a page's tab says that its login has an account.
@riverpod
bool vaultShowBadge(Ref ref) =>
    ref.watch(jsonValueByPathProvider(vaultShowBadgePath)) != false;

/// Whether the vaults lock with the session.
@riverpod
bool vaultLockWithSession(Ref ref) =>
    ref.watch(jsonValueByPathProvider(vaultLockWithSessionPath)) == true;

/// The sites (`https://example.org`) whose logins are not announced.
@riverpod
List<String> vaultIgnoredSites(Ref ref) =>
    _strings(ref.watch(jsonValueByPathProvider(vaultIgnoredSitesPath)));

/// The KeePass database file the user chose, by its path.
@riverpod
String? vaultKeePassDatabase(Ref ref) =>
    _path(ref.watch(jsonValueByPathProvider(vaultKeePassDatabasePath)));

/// The key file opening the KeePass database with its master password.
@riverpod
String? vaultKeePassKeyFile(Ref ref) =>
    _path(ref.watch(jsonValueByPathProvider(vaultKeePassKeyFilePath)));

String? _path(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

List<String> _strings(Object? value) => [
  if (value is List)
    for (final item in value)
      if (item is String) item,
];

/// Turns the password manager of [provider] on or off.
void setVaultEnabled(WidgetRef ref, String provider, {required bool enabled}) =>
    ref
        .read(settingsPropertiesProvider.notifier)
        .updateProperty(vaultProvidersPath, [
          for (final other in ref.read(enabledVaultsProvider))
            if (other != provider) other,
          if (enabled) provider,
        ]);

/// Announces the logins of [site] or not.
void setVaultSiteIgnored(WidgetRef ref, String site, {required bool ignored}) =>
    ref
        .read(settingsPropertiesProvider.notifier)
        .updateProperty(vaultIgnoredSitesPath, [
          for (final other in ref.read(vaultIgnoredSitesProvider))
            if (other != site) other,
          if (ignored) site,
        ]);

/// Chooses the file of the KeePass setting at [path]
/// ([vaultKeePassDatabasePath] or [vaultKeePassKeyFilePath]), or forgets it.
void setVaultKeePassFile(WidgetRef ref, String path, String? file) =>
    ref.read(settingsPropertiesProvider.notifier).updateProperty(path, file);
