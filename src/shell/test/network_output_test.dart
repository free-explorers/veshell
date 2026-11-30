import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/network/model/network_output.dart';
import 'package:shell/overview/helm/control_panel/network/widget/network_output_menu.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The shell's icons drawing [icon] (they are not [Icon]s).
Finder _shellIcon(IconData icon) => find.byWidgetPredicate(
  (widget) => widget is ShellIcon && widget.icon == icon,
);

void main() {
  group('preferredOutput', () {
    test('is automatic while every profile leaves the choice', () {
      expect(preferredOutput({'eth': -1, 'wlan': -1}), isNull);
      expect(preferredOutput({}), isNull);
    });

    test('is the device with the lowest explicit metric', () {
      expect(preferredOutput({'eth': -1, 'wlan': 50}), 'wlan');
      expect(preferredOutput({'eth': 20, 'wlan': 50}), 'eth');
    });
  });

  group('outputChanges', () {
    test('prefers the chosen device and leaves the others automatic', () {
      expect(outputChanges({'eth': -1, 'wlan': -1}, 'wlan'), {'wlan': 50});
      expect(outputChanges({'eth': -1, 'wlan': 50}, 'eth'), {
        'eth': 50,
        'wlan': -1,
      });
    });

    test('automatic resets the explicit metrics only', () {
      expect(outputChanges({'eth': -1, 'wlan': 50}, null), {'wlan': -1});
      expect(outputChanges({'eth': -1, 'wlan': -1}, null), isEmpty);
    });

    test('a choice already made changes nothing', () {
      expect(outputChanges({'eth': -1, 'wlan': 50}, 'wlan'), isEmpty);
    });
  });

  group('settings', () {
    final settings = {
      'connection': {'id': const DBusString('home')},
      'ipv4': {'method': const DBusString('auto')},
      '802-11-wireless-security': {'key-mgmt': const DBusString('wpa-psk')},
    };

    test('a profile without a route metric leaves the choice', () {
      expect(routeMetricOf(settings), autoRouteMetric);
      expect(
        routeMetricOf({
          'ipv4': {'route-metric': const DBusInt64(50)},
        }),
        50,
      );
    });

    test('the metric goes to both IPv4 and IPv6, the rest kept', () {
      final updated = withRouteMetric(settings, 50);
      expect(updated['ipv4'], {
        'method': const DBusString('auto'),
        'route-metric': const DBusInt64(50),
      });
      expect(updated['ipv6'], {'route-metric': const DBusInt64(50)});
      expect(updated['connection'], settings['connection']);
    });

    test('secrets are merged back, the update keeping the password', () {
      final merged = withSecrets(settings, {
        '802-11-wireless-security': {'psk': const DBusString('secret12')},
      });
      expect(merged['802-11-wireless-security'], {
        'key-mgmt': const DBusString('wpa-psk'),
        'psk': const DBusString('secret12'),
      });
    });
  });

  group('NetworkOutputButton', () {
    final chosen = <String?>[];

    Future<void> pump(
      WidgetTester tester, {
      String? choice,
      String? primary = 'eth',
      bool wifiConnected = true,
    }) async {
      chosen.clear();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: shellLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: NetworkOutputButton(
                entries: [
                  (
                    device: 'eth',
                    icon: MdiIcons.ethernet,
                    label: 'Ethernet',
                    subtitle: 'Connected',
                    enabled: true,
                  ),
                  (
                    device: 'wlan',
                    icon: MdiIcons.wifi,
                    label: 'Wifi',
                    subtitle: 'Super Wifi',
                    enabled: wifiConnected,
                  ),
                ],
                chosen: choice,
                primary: primary,
                onSelected: chosen.add,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('shows the device carrying the traffic', (tester) async {
      await pump(tester);
      expect(_shellIcon(MdiIcons.ethernet), findsOneWidget);
      await pump(tester, primary: 'wlan');
      expect(_shellIcon(MdiIcons.wifi), findsOneWidget);
    });

    testWidgets('lists auto first, the choice checked', (tester) async {
      await pump(tester);
      await tester.tap(find.byTooltip('Network output'));
      await tester.pumpAndSettle();
      expect(find.text('Auto'), findsOneWidget);
      expect(find.text('Wired first'), findsOneWidget);
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text('Auto'),
            matching: find.byType(ListTile),
          ),
          matching: _shellIcon(MdiIcons.check),
        ),
        findsOneWidget,
      );
    });

    testWidgets('choosing a device or automatic reports it', (tester) async {
      await pump(tester, choice: 'wlan');
      await tester.tap(find.byTooltip('Network output'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ethernet'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Network output'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Auto'));
      await tester.pumpAndSettle();
      expect(chosen, ['eth', null]);
    });

    testWidgets('a disconnected device cannot be chosen', (tester) async {
      await pump(tester, wifiConnected: false);
      await tester.tap(find.byTooltip('Network output'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wifi'));
      await tester.pumpAndSettle();
      expect(chosen, isEmpty);
    });
  });
}
