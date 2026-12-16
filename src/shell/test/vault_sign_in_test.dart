import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_profile.serializable.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_sign_in_form.dart';

/// The compositor, with an account asking for a second step.
class _Compositor {
  String status = 'not_signed_in';
  bool newDevice = false;
  final signIns = <Map<Object?, Object?>>[];

  Object _vault() => {
    'status': status,
    'capabilities': {'unlock': 'password', 'lock': true, 'sign_in': true},
  };

  Future<Object?> answer(MethodCall call) async {
    final arguments = call.arguments as Map<Object?, Object?>;
    switch (call.method) {
      case 'vault_status':
        return _vault();
      case 'vault_sign_in':
        signIns.add(arguments);
        if (arguments['server'] case final String server
            when !server.startsWith('https://')) {
          throw PlatformException(code: 'bad_request');
        }
        if (arguments['password'] != 'master') {
          throw PlatformException(code: 'wrong_password');
        }
        final step = arguments['step'] as Map<Object?, Object?>?;
        switch (step?['kind']) {
          case null when newDevice:
            return {'next': 'new_device_code'};
          case null:
            return {
              'next': 'second_step',
              'methods': ['authenticator', 'email'],
            };
          case 'send_email':
            return {'next': 'email_sent'};
          case 'code' || 'new_device_code' when step!['code'] != '424242':
            throw PlatformException(code: 'wrong_code');
        }
        status = 'ready';
        return {'next': 'done', 'status': 'ready'};
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Compositor compositor;
  late ProviderContainer container;
  late bool done;

  setUp(() {
    compositor = _Compositor();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('platform', JSONMethodCodec()),
          compositor.answer,
        );
  });

  Future<void> open(WidgetTester tester) async {
    done = false;
    container = ProviderContainer(
      overrides: [
        vaultProfilesProvider.overrideWith(_Profiles.new),
        vaultLockWithSessionProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultSignInForm(
                provider: 'bitwarden',
                onDone: () => done = true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder field(String label) =>
      find.widgetWithText(TextField, label, skipOffstage: false);

  Future<void> signIn(WidgetTester tester, {required String password}) async {
    await tester.enterText(field('E-mail address'), 'alice@example.org');
    await tester.enterText(field('Master password'), password);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();
  }

  testWidgets('a wrong master password is said, and typed again', (
    tester,
  ) async {
    await open(tester);
    await signIn(tester, password: 'wrong');
    expect(
      find.text('Wrong e-mail address or master password'),
      findsOneWidget,
    );
    final password = tester.widget<TextField>(field('Master password'));
    expect(password.controller!.text, isEmpty);
    expect(password.obscureText, isTrue);
  });

  testWidgets('the master password may be seen', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    expect(
      tester.widget<TextField>(field('Master password')).obscureText,
      isFalse,
    );
    await tester.tap(find.byTooltip('Hide password'));
    await tester.pump();
    expect(
      tester.widget<TextField>(field('Master password')).obscureText,
      isTrue,
    );
  });

  testWidgets('a second step by e-mail, then the vault is ready', (
    tester,
  ) async {
    await open(tester);
    await signIn(tester, password: 'master');
    expect(compositor.signIns.single, {
      'provider': 'bitwarden',
      'server': 'https://vault.bitwarden.com',
      'email': 'alice@example.org',
      'password': 'master',
      'step': null,
    });
    expect(find.text('Two-step login'), findsOneWidget);
    expect(find.text('Enter the code of your authenticator app'), findsOne);

    await tester.tap(find.text('E-mail'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send the code'));
    await tester.pumpAndSettle();
    expect(compositor.signIns.last['step'], {'kind': 'send_email'});
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Send the code'))
          .onPressed,
      isNull,
    );

    await tester.enterText(field('Code'), '000000');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Next'));
    await tester.pumpAndSettle();
    expect(find.text('Wrong or expired code'), findsOneWidget);

    await tester.enterText(field('Code'), ' 424242 ');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Next'));
    await tester.pumpAndSettle();
    expect(compositor.signIns.last['step'], {
      'kind': 'code',
      'method': 'email',
      'code': '424242',
    });
    expect(compositor.signIns.last['password'], 'master');
    expect(done, isTrue);
    expect(
      container.read(vaultsProvider)['bitwarden']?.status,
      VaultStatus.ready,
    );
    // The account names the vault.
    expect(
      container.read(vaultProfilesProvider).single,
      const VaultProfile(
        id: 'bitwarden',
        kind: 'bitwarden',
        email: 'alice@example.org',
        server: 'https://vault.bitwarden.com',
      ),
    );
  });

  testWidgets('a new device is verified by its code', (tester) async {
    compositor.newDevice = true;
    await open(tester);
    await signIn(tester, password: 'master');
    expect(
      find.text('New device: enter the code sent by e-mail'),
      findsOneWidget,
    );
    await tester.enterText(field('Code'), '424242');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Next'));
    await tester.pumpAndSettle();
    expect(compositor.signIns.last['step'], {
      'kind': 'new_device_code',
      'code': '424242',
    });
    expect(done, isTrue);
  });

  testWidgets('a self-hosted server is reached over HTTPS', (tester) async {
    await open(tester);
    await tester.tap(find.text('bitwarden.com'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Self-hosted').last);
    await tester.pumpAndSettle();
    await tester.enterText(field('Server address'), 'vault.example.org');
    await signIn(tester, password: 'master');
    expect(compositor.signIns.single['server'], 'https://vault.example.org');
  });

  testWidgets('the server is chosen in a list', (tester) async {
    await open(tester);
    expect(find.text('Server address'), findsNothing);
    await tester.tap(find.text('bitwarden.com'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('bitwarden.eu').last);
    await tester.pumpAndSettle();
    await signIn(tester, password: 'master');
    expect(compositor.signIns.single['server'], 'https://vault.bitwarden.eu');
  });
}

/// The account being added.
class _Profiles extends VaultProfiles {
  @override
  List<VaultProfile> build() => const [
    VaultProfile(id: 'bitwarden', kind: 'bitwarden'),
  ];

  @override
  void change(VaultProfile profile) => state = [profile];
}
