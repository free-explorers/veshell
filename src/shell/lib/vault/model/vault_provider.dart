import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/l10n/l10n.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';

/// The kinds of vaults the user may add, by their provider's name
/// (`src/embedder/vault/`).
const vaultKinds = ['bitwarden', 'keepass'];

/// The name of the password manager of [kind].
String vaultKindName(String kind) => switch (kind) {
  'bitwarden' => 'Bitwarden',
  'keepass' => 'KeePass',
  _ => kind,
};

/// What [profile] is called: its account, its file, else its manager.
String vaultName(VaultProfile? profile) {
  if (profile == null) {
    return '';
  }
  return vaultAccountName(profile) ?? vaultKindName(profile.kind);
}

/// [profile]'s account (Bitwarden) or file (KeePass), if it has one yet.
String? vaultAccountName(VaultProfile profile) => switch (profile.kind) {
  'bitwarden' => profile.email,
  'keepass' => switch (profile.database) {
    final database? => p.basenameWithoutExtension(database),
    null => null,
  },
  _ => null,
};

/// [profile]'s vault in words.
String vaultStatusLabel(
  AppLocalizations l10n,
  VaultProfile? profile,
  VaultStatus status,
) {
  final name = vaultName(profile);
  return switch (status) {
    VaultStatus.unavailable => l10n.vaultUnavailable(name),
    VaultStatus.notInstalled => l10n.vaultNotInstalled(name),
    VaultStatus.notRunning => l10n.vaultNotRunning(name),
    // A KeePass file has no account: what it lacks is the file.
    VaultStatus.notSignedIn when profile?.kind == 'keepass' =>
      l10n.vaultNoDatabase(name),
    VaultStatus.notSignedIn => l10n.vaultNotSignedIn(name),
    VaultStatus.locked => l10n.vaultLocked(name),
    VaultStatus.ready => l10n.vaultReady(name),
  };
}

/// The icon of a vault of [kind].
IconData vaultKindIcon(String kind) => switch (kind) {
  'bitwarden' => MdiIcons.shieldKey,
  _ => MdiIcons.fileKey,
};

/// [status] in a word, beside the vault's name.
String vaultStateLabel(
  AppLocalizations l10n,
  VaultProfile profile,
  VaultStatus? status,
) => switch (status) {
  null => '…',
  VaultStatus.ready => l10n.vaultUnlocked,
  VaultStatus.locked => l10n.vaultLockedShort,
  VaultStatus.notSignedIn when profile.kind == 'keepass' =>
    l10n.vaultFileMissing,
  VaultStatus.notSignedIn => l10n.vaultSignedOut,
  VaultStatus.unavailable ||
  VaultStatus.notInstalled ||
  VaultStatus.notRunning => l10n.vaultNotAnswering,
};
