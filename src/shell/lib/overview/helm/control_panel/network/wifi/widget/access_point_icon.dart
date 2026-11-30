import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// An access point's signal strength, with a lock when it is protected.
class AccessPointIcon extends StatelessWidget {
  const AccessPointIcon({required this.accessPoint, this.color, super.key});

  final NetworkManagerAccessPoint accessPoint;
  final Color? color;

  @override
  Widget build(BuildContext context) => WifiStrengthIcon(
    strength: accessPoint.strength,
    isSecured: accessPoint.flags.contains(
      NetworkManagerWifiAccessPointFlag.privacy,
    ),
    color: color,
  );
}

/// A signal [strength] (0 to 100), with a lock when [isSecured].
class WifiStrengthIcon extends StatelessWidget {
  const WifiStrengthIcon({
    required this.strength,
    required this.isSecured,
    this.color,
    super.key,
  });

  final int strength;
  final bool isSecured;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return ShellIcon(switch (strength) {
      < 20 => isSecured ? MdiIcons.wifiStrength1Lock : MdiIcons.wifiStrength1,
      < 40 => isSecured ? MdiIcons.wifiStrength2Lock : MdiIcons.wifiStrength2,
      < 60 => isSecured ? MdiIcons.wifiStrength3Lock : MdiIcons.wifiStrength3,
      _ => isSecured ? MdiIcons.wifiStrength4Lock : MdiIcons.wifiStrength4,
    }, color: color);
  }
}
