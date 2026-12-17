import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/l10n/app_localizations_en.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_keepass_file_chooser.dart';

/// The vaults the user added, as they change them.
class _Profiles extends VaultProfiles {
  @override
  List<VaultProfile> build() => const [
    VaultProfile(id: 'k1', kind: 'keepass', database: '/vaults/first.kdbx'),
    VaultProfile(id: 'b1', kind: 'bitwarden'),
  ];

  @override
  void change(VaultProfile profile) => state = [
    for (final other in state)
      if (other.id == profile.id) profile else other,
  ];

  void addOne(VaultProfile profile) => state = [...state, profile];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group("KeePassXC's last database", () {
    late Directory home;

    setUp(() => home = Directory.systemTemp.createTempSync('veshell-home'));
    tearDown(() => home.deleteSync(recursive: true));

    void lastActive(String path) {
      File('${home.path}/.cache/keepassxc/keepassxc.ini')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '[General]\nConfigVersion=2\nLastActiveDatabase=$path\n',
        );
    }

    test('is offered while it is there', () async {
      final database = File('${home.path}/Passwords.kdbx')..createSync();
      lastActive(database.path);
      expect(await keePassXcLastDatabase(home.path), database.path);
      database.deleteSync();
      expect(await keePassXcLastDatabase(home.path), isNull);
    });

    test('is none without KeePassXC', () async {
      expect(await keePassXcLastDatabase(home.path), isNull);
      expect(await keePassXcLastDatabase(null), isNull);
    });
  });

  test('a vault is named by its account, else its file', () {
    final l10n = AppLocalizationsEn();
    const keepass = VaultProfile(
      id: 'k1',
      kind: 'keepass',
      database: '/vaults/Passwords.kdbx',
    );
    const bitwarden = VaultProfile(id: 'b1', kind: 'bitwarden');
    expect(vaultName(keepass), 'Passwords');
    expect(vaultName(keepass.copyWith(database: null)), 'KeePass');
    expect(vaultName(bitwarden), 'Bitwarden');
    expect(
      vaultName(bitwarden.copyWith(email: 'bob@example.org')),
      'bob@example.org',
    );
    expect(
      vaultStatusLabel(
        l10n,
        keepass.copyWith(database: null),
        VaultStatus.notSignedIn,
      ),
      'No KeePass database chosen',
    );
    expect(
      vaultStatusLabel(l10n, bitwarden, VaultStatus.notSignedIn),
      'Not signed in to Bitwarden',
    );
    // Nothing written of what a profile has not.
    expect(bitwarden.toJson(), {'id': 'b1', 'kind': 'bitwarden'});
  });

  test('the profiles are given to the compositor; a changed one is asked '
      'about again', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('platform', JSONMethodCodec()),
          (call) async {
            calls.add(call);
            return call.method == 'vault_status' ? {'status': 'locked'} : null;
          },
        );
    final container = ProviderContainer(
      overrides: [
        vaultProfilesProvider.overrideWith(_Profiles.new),
        vaultLockWithSessionProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    container.listen(vaultsProvider, (_, _) {});
    await pumpEventQueue();
    expect(calls.single.method, 'vault_configure');
    expect((calls.single.arguments as Map)['profiles'], [
      {'id': 'k1', 'kind': 'keepass', 'database': '/vaults/first.kdbx'},
      {'id': 'b1', 'kind': 'bitwarden'},
    ]);

    calls.clear();
    final profiles = container.read(vaultProfilesProvider.notifier) as _Profiles
      ..change(
        const VaultProfile(
          id: 'k1',
          kind: 'keepass',
          database: '/vaults/second.kdbx',
        ),
      );
    await pumpEventQueue();
    expect(calls.map((call) => call.method), [
      'vault_configure',
      'vault_status',
    ]);
    expect(calls.last.arguments, {'provider': 'k1'});
    expect(container.read(vaultsProvider)['k1']?.status, VaultStatus.locked);

    // A new one starts when something asks for it.
    calls.clear();
    profiles.addOne(const VaultProfile(id: 'k2', kind: 'keepass'));
    await pumpEventQueue();
    expect(calls.map((call) => call.method), ['vault_configure']);
  });
}
