import 'package:shell/l10n/l10n.dart';
import 'package:shell/vault/model/vault.serializable.dart';

/// The password managers the settings offer, by their provider's name
/// (`src/embedder/vault/`).
const vaultProviders = ['keepassxc', 'keepass', 'bitwarden'];

/// The name of [provider]'s password manager.
String vaultName(String provider) => switch (provider) {
  'keepassxc' => 'KeePassXC',
  'keepass' => 'KeePass',
  'bitwarden' => 'Bitwarden',
  _ => provider,
};

/// What [provider] needs from the user before it can be used.
String? vaultSetup(AppLocalizations l10n, String provider) =>
    switch (provider) {
      'keepassxc' => l10n.vaultKeePassXcSetup,
      'keepass' => l10n.vaultKeePassSetup,
      'bitwarden' => l10n.vaultBitwardenSignInSetup,
      _ => null,
    };

/// [provider]'s vault in words.
String vaultStatusLabel(
  AppLocalizations l10n,
  String provider,
  VaultStatus status,
) {
  final name = vaultName(provider);
  return switch (status) {
    VaultStatus.unavailable => l10n.vaultUnavailable(name),
    VaultStatus.notInstalled => l10n.vaultNotInstalled(name),
    VaultStatus.notRunning => l10n.vaultNotRunning(name),
    // A KeePass file has no account: what it lacks is the file.
    VaultStatus.notSignedIn when provider == 'keepass' => l10n.vaultNoDatabase(
      name,
    ),
    VaultStatus.notSignedIn => l10n.vaultNotSignedIn(name),
    VaultStatus.locked => l10n.vaultLocked(name),
    VaultStatus.ready => l10n.vaultReady(name),
  };
}
