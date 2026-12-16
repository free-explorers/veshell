import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shell/l10n/app_localizations_en.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/settings/vault_keepass_files.dart';

/// The database setting, as the user changes it.
class _Database extends Notifier<String?> {
  @override
  String? build() => '/vaults/first.kdbx';

  String? get path => state;
  set path(String? path) => state = path;
}

final _database = NotifierProvider<_Database, String?>(_Database.new);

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

  test('a KeePass file without its database says so', () {
    final l10n = AppLocalizationsEn();
    expect(
      vaultStatusLabel(l10n, 'keepass', VaultStatus.notSignedIn),
      'No KeePass database chosen',
    );
    expect(
      vaultStatusLabel(l10n, 'bitwarden', VaultStatus.notSignedIn),
      'Not signed in to Bitwarden',
    );
  });

  test(
    'another database is given to the compositor, then asked about',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('platform', JSONMethodCodec()),
            (call) async {
              calls.add(call);
              return call.method == 'vault_status'
                  ? {'status': 'locked'}
                  : null;
            },
          );
      final container = ProviderContainer(
        overrides: [
          enabledVaultsProvider.overrideWithValue(const ['keepass']),
          vaultLockWithSessionProvider.overrideWithValue(false),
          vaultKeePassDatabaseProvider.overrideWith(
            (ref) => ref.watch(_database),
          ),
          vaultKeePassKeyFileProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);
      container.listen(vaultsProvider, (_, _) {});
      await pumpEventQueue();
      expect(calls.single.method, 'vault_configure');
      expect((calls.single.arguments as Map)['keepass'], {
        'database': '/vaults/first.kdbx',
        'keyFile': null,
      });

      calls.clear();
      container.read(_database.notifier).path = '/vaults/second.kdbx';
      await pumpEventQueue();
      expect(calls.map((call) => call.method), [
        'vault_configure',
        'vault_status',
      ]);
      expect(
        ((calls.first.arguments as Map)['keepass'] as Map)['database'],
        '/vaults/second.kdbx',
      );
      expect(
        container.read(vaultsProvider)['keepass']?.status,
        VaultStatus.locked,
      );
    },
  );
}
