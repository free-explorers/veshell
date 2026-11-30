import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_connection.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/model/wifi_network.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/available_access_point_list.dart';

typedef _Network = WifiNetwork<WifiAccessPointInfo, String>;

_Network _network(
  String ssid, {
  WifiSecurity security = WifiSecurity.psk,
  String? saved,
  bool isActive = false,
}) {
  final info = (
    ssid: utf8.encode(ssid),
    strength: 60,
    frequency: 2412,
    isMesh: false,
    security: security,
  );
  return WifiNetwork(
    ssid: ssid,
    accessPoints: [info],
    best: info,
    savedConnection: saved,
    isActive: isActive,
  );
}

/// The calls the list made, in order.
final _calls = <String>[];

Widget _list(
  List<_Network> networks, {
  bool isRadioOn = true,
  bool isScanning = false,
  String? connectingSsid,
  String? failedSsid,
  WifiFailure? failure,
}) => MaterialApp(
  localizationsDelegates: shellLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        WifiNetworkList<WifiAccessPointInfo, String>(
          isRadioOn: isRadioOn,
          isScanning: isScanning,
          activeState: 'Connected',
          networks: networks,
          connectingSsid: connectingSsid,
          failedSsid: failedSsid,
          failure: failure,
          onConnect: (network, password) async =>
              _calls.add('connect ${network.ssid} $password'),
          onDisconnect: (network) async =>
              _calls.add('disconnect ${network.ssid}'),
          onForget: (network) async => _calls.add('forget ${network.ssid}'),
        ),
      ],
    ),
  ),
);

Future<void> _pump(
  WidgetTester tester,
  List<_Network> networks, {
  bool isRadioOn = true,
  bool isScanning = false,
  String? failedSsid,
  WifiFailure? failure,
}) async {
  _calls.clear();
  await tester.pumpWidget(
    _list(
      networks,
      isRadioOn: isRadioOn,
      isScanning: isScanning,
      failedSsid: failedSsid,
      failure: failure,
    ),
  );
  await tester.pumpAndSettle();
}

IconButton _connectButton(WidgetTester tester) => tester.widget<IconButton>(
  find.ancestor(
    of: find.byTooltip('Connect'),
    matching: find.byType(IconButton),
  ),
);

void main() {
  group('empty list', () {
    testWidgets('says the radio is off', (tester) async {
      await _pump(tester, [_network('home')], isRadioOn: false);
      expect(find.text('Wi-Fi is off'), findsOneWidget);
      expect(find.textContaining('home'), findsNothing);
    });

    testWidgets('says it is searching during a scan', (tester) async {
      await _pump(tester, [], isScanning: true);
      expect(find.text('Searching for networks…'), findsOneWidget);
    });

    testWidgets('says it found nothing after a scan', (tester) async {
      await _pump(tester, []);
      expect(find.text('No networks found'), findsOneWidget);
    });
  });

  testWidgets('the active network shows its state and disconnects', (
    tester,
  ) async {
    await _pump(tester, [_network('home', saved: 'p', isActive: true)]);
    expect(find.text('Connected'), findsOneWidget);
    await tester.tap(find.byTooltip('Disconnect'));
    expect(_calls, ['disconnect home']);
  });

  testWidgets('a saved network connects on a tap, and forgets from its menu', (
    tester,
  ) async {
    await _pump(tester, [_network('office', saved: 'p')]);
    expect(find.text('Saved'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.textContaining('office'));
    await tester.tap(find.byType(PopupMenuButton<void>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forget'));
    await tester.pumpAndSettle();
    expect(_calls, ['connect office null', 'forget office']);
  });

  testWidgets('an open network joins on a tap, without a password', (
    tester,
  ) async {
    await _pump(tester, [_network('cafe', security: WifiSecurity.open)]);
    await tester.tap(find.textContaining('cafe'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(_calls, ['connect cafe null']);
  });

  group('password field', () {
    testWidgets('opens on a protected network and sends a valid password', (
      tester,
    ) async {
      await _pump(tester, [_network('neighbour')]);
      await tester.tap(find.textContaining('neighbour'));
      await tester.pumpAndSettle();
      expect(find.text('8 to 63 characters'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'short');
      await tester.pump();
      expect(_connectButton(tester).onPressed, isNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      expect(_calls, isEmpty);

      await tester.enterText(find.byType(TextField), 'long enough');
      await tester.pump();
      expect(_connectButton(tester).onPressed, isNotNull);
      await tester.tap(find.byTooltip('Connect'));
      await tester.pumpAndSettle();
      expect(_calls, ['connect neighbour long enough']);
      // Sent: the field closes.
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('shows and hides the password', (tester) async {
      await _pump(tester, [_network('neighbour')]);
      await tester.tap(find.textContaining('neighbour'));
      await tester.pumpAndSettle();
      bool obscured() =>
          tester.widget<EditableText>(find.byType(EditableText)).obscureText;
      expect(obscured(), isTrue);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(obscured(), isFalse);
      await tester.tap(find.byTooltip('Hide password'));
      await tester.pump();
      expect(obscured(), isTrue);
    });

    testWidgets('starts empty when it opens again', (tester) async {
      await _pump(tester, [_network('neighbour')]);
      await tester.tap(find.textContaining('neighbour'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'typed');
      await tester.tap(find.textContaining('neighbour'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.textContaining('neighbour'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    });
  });

  testWidgets('the network being connected to shows a spinner, and no other '
      'network can be chosen meanwhile', (tester) async {
    _calls.clear();
    await tester.pumpWidget(
      _list([
        _network('office', saved: 'p'),
        _network('cafe', security: WifiSecurity.open),
      ], connectingSsid: 'office'),
    );
    await tester.pump();
    expect(find.text('Connecting…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.textContaining('cafe'));
    expect(_calls, isEmpty);
  });

  testWidgets('a failure is named under its network', (tester) async {
    await _pump(
      tester,
      [_network('office', saved: 'p')],
      failedSsid: 'office',
      failure: WifiFailure.notAllowed,
    );
    expect(find.text('Not allowed by the system'), findsOneWidget);
    expect(find.text('Saved'), findsNothing);
  });

  testWidgets('a wrong password opens the saved network field again', (
    tester,
  ) async {
    await _pump(tester, [_network('office', saved: 'p')]);
    expect(find.byType(TextField), findsNothing);
    await tester.pumpWidget(
      _list(
        [_network('office', saved: 'p')],
        failedSsid: 'office',
        failure: WifiFailure.wrongPassword,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Wrong password'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'the right one');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(_calls, ['connect office the right one']);
  });

  testWidgets('a saved network without its password asks for it', (
    tester,
  ) async {
    await _pump(
      tester,
      [_network('office', saved: 'p')],
      failedSsid: 'office',
      failure: WifiFailure.passwordNeeded,
    );
    expect(find.text('Password needed'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);

    // The next request clears the failure, and closes the field it opened.
    await tester.pumpWidget(_list([_network('office', saved: 'p')]));
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('an unsupported network names the tools that set it up', (
    tester,
  ) async {
    await _pump(tester, [
      _network('eduroam', security: WifiSecurity.enterprise),
    ]);
    expect(find.text('Set up with nmcli or nmtui'), findsOneWidget);
    await tester.tap(find.textContaining('eduroam'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(_calls, isEmpty);
  });

  testWidgets('a saved unsupported network still connects', (tester) async {
    await _pump(tester, [
      _network('eduroam', security: WifiSecurity.enterprise, saved: 'p'),
    ]);
    await tester.tap(find.textContaining('eduroam'));
    expect(_calls, ['connect eduroam null']);
  });
}
