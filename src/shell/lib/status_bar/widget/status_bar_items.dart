import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nm/nm.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/display/provider/display_brightness.dart';
import 'package:shell/overview/helm/control_panel/network/widget/device_status.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/access_point_icon.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/access_point_label.dart';
import 'package:shell/overview/helm/control_panel/network/wifi/widget/wifi_control.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/upower_battery_device.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/widget/battery_card.dart';
import 'package:shell/overview/model/helm_card.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/platform/model/request/switch_keyboard_layout/switch_keyboard_layout.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/settings/model/keyboard_layout.dart';
import 'package:shell/settings/provider/util/json_value_by_path.dart';
import 'package:shell/shared/nm/provider/nm_client.dart';
import 'package:shell/shared/nm/provider/nm_device.dart';
import 'package:shell/shared/nm/provider/nm_devices.dart';
import 'package:shell/shared/provider/now_date_time.dart';
import 'package:shell/shared/pulseaudio/provider/active_recording.dart';
import 'package:shell/shared/pulseaudio/provider/default_sink.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_audio.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_server_info.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_sink_list.dart';
import 'package:shell/shared/widget/scroll_stepper.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/status_bar/model/clock_format.dart';
import 'package:shell/status_bar/provider/active_keyboard_layout.dart';
import 'package:shell/status_bar/provider/status_bar_settings.dart';
import 'package:shell/system_tray/model/tray_item.dart';
import 'package:shell/system_tray/provider/system_tray_manager.dart';
import 'package:shell/system_tray/widget/tray_item_button.dart';
import 'package:shell/theme/provider/monospace_font_family.dart';

/// The colours of the status bar, a shade darker than the workspace panel
/// it is drawn next to.
({Color background, Color foreground}) statusBarColors(ThemeData theme) {
  final isDark = theme.colorScheme.brightness == Brightness.dark;
  final panelColor = isDark
      ? theme.colorScheme.surface
      : theme.colorScheme.primary;
  return (
    background: Color.alphaBlend(statusBarShade(theme), panelColor),
    foreground: isDark
        ? theme.colorScheme.onSurface
        : theme.colorScheme.onPrimary,
  );
}

/// The translucent shade the status bar darkens what it is drawn over with.
Color statusBarShade(ThemeData theme) => Colors.black.withValues(
  alpha: theme.colorScheme.brightness == Brightness.dark ? 0.45 : 0.3,
);

/// The icon and text style of the status bar's items, in [foreground].
class StatusBarItemTheme extends StatelessWidget {
  const StatusBarItemTheme({
    required this.foreground,
    required this.child,
    this.iconSize = 16,
    this.fontSize = 14,
    this.axis = Axis.horizontal,
    super.key,
  });

  final Color foreground;

  /// The size of the icons, the tray's included.
  final double iconSize;

  final double fontSize;

  /// The direction the items follow each other in.
  final Axis axis;
  final Widget child;

  @override
  Widget build(BuildContext context) => _StatusBarAxis(
    axis: axis,
    child: IconTheme.merge(
      data: IconThemeData(color: foreground, size: iconSize),
      child: DefaultTextStyle.merge(
        style: Theme.of(context).textTheme.labelLarge!.copyWith(
          color: foreground,
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
        ),
        child: child,
      ),
    ),
  );
}

/// Tells the items the direction of the status bar they are in.
class _StatusBarAxis extends InheritedWidget {
  const _StatusBarAxis({required this.axis, required super.child});

  final Axis axis;

  /// Horizontal outside of a [StatusBarItemTheme].
  static Axis of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_StatusBarAxis>()?.axis ??
      Axis.horizontal;

  /// Where the items' tooltips go: null, below them, in a horizontal bar.
  static TooltipPositionDelegate? tooltipPositionOf(BuildContext context) =>
      switch (of(context)) {
        Axis.horizontal => null,
        Axis.vertical => _besideTarget,
      };

  @override
  bool updateShouldNotify(_StatusBarAxis oldWidget) => axis != oldWidget.axis;
}

/// Places a tooltip beside its target, on the side that has the most room, so
/// it does not cover the next items of a vertical bar.
Offset _besideTarget(TooltipPositionContext context) {
  const gap = 8.0;
  final TooltipPositionContext(
    :target,
    :targetSize,
    :tooltipSize,
    :overlaySize,
  ) = context;
  final reach = targetSize.width / 2 + gap;
  return Offset(
    target.dx < overlaySize.width / 2
        ? target.dx + reach
        : target.dx - reach - tooltipSize.width,
    (target.dy - tooltipSize.height / 2).clamp(
      0,
      max(0, overlaySize.height - tooltipSize.height),
    ),
  );
}

/// The status icons the settings enable: the system tray, keyboard layout,
/// Ethernet, Wi-Fi, microphone, volume, brightness, battery. Each item keeps its own
/// margin, so one with nothing to show leaves no gap.
class StatusBarIcons extends ConsumerWidget {
  const StatusBarIcons({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(statusBarSettingsProvider);
    return Flex(
      direction: _StatusBarAxis.of(context),
      mainAxisSize: MainAxisSize.min,
      // Each item takes hits over the whole thickness of the bar.
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (settings.showSystemTray) const StatusBarSystemTray(),
        if (settings.showKeyboardLayout) const _KeyboardLayoutStatus(),
        if (settings.showEthernet) const _EthernetStatusIcon(),
        if (settings.showWifi)
          _WifiStatusIcon(yieldsToEthernet: settings.showEthernet),
        if (settings.showMicrophone) const _MicrophoneStatusIcon(),
        if (settings.showVolume) const _VolumeStatusIcon(),
        if (settings.showBrightness) const _BrightnessStatusIcon(),
        if (settings.showBattery)
          _BatteryStatus(showPercentage: settings.showBatteryPercentage),
      ],
    );
  }
}

/// The system tray's icons, before the system status: every item but the
/// passive ones, which have nothing to report. The notch and the top panel
/// grow to fit them all.
class StatusBarSystemTray extends ConsumerWidget {
  const StatusBarSystemTray({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(statusBarSettingsProvider).showSystemTray) {
      return const SizedBox.shrink();
    }
    final items = ref
        .watch(systemTrayManagerProvider)
        .where((item) => item.status != TrayItemStatus.passive);
    return Flex(
      direction: _StatusBarAxis.of(context),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items)
          TrayItemButton(
            key: ValueKey(item.id),
            item: item,
            iconSize: IconTheme.of(context).size!,
            // Looks like the bar's own items: square, padded alike.
            padding: const EdgeInsets.all(4),
            borderRadius: BorderRadius.zero,
            tooltipPosition: _StatusBarAxis.tooltipPositionOf(context),
          ),
      ],
    );
  }
}

/// The time, when the settings enable it, in their format.
class StatusBarClock extends ConsumerWidget {
  const StatusBarClock({this.padding = EdgeInsetsDirectional.zero, super.key});

  /// Room added inside it, so the space around it still takes its hits.
  final EdgeInsetsDirectional padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(statusBarSettingsProvider);
    if (!settings.showClock) return const SizedBox.shrink();
    return _StatusClock(format: settings.clockFormat, padding: padding);
  }
}

/// One item of the status bar, with the margin that separates it from the next:
/// what it shows, its [tooltip], and what it does.
///
/// Every item answers the same buttons: a click goes to the Helm ([onTap]),
/// a middle or secondary click takes the short path ([onShortcut]), such as
/// muting, and a button without an action is ignored. It reaches the whole
/// thickness of the bar, up to the edge of the screen, and keeps no margin: its
/// padding separates it from the next, so the bar has no gap between items.
class _StatusItem extends StatelessWidget {
  const _StatusItem({
    required this.tooltip,
    required this.child,
    this.tooltipKey,
    this.onTap,
    this.onShortcut,
    this.padding = EdgeInsetsDirectional.zero,
  });

  /// Room added to its own.
  final EdgeInsetsDirectional padding;

  final String tooltip;
  final GlobalKey<TooltipState>? tooltipKey;

  /// Goes to the Helm.
  final VoidCallback? onTap;

  /// The short path, on a middle or secondary click. Also what a long press
  /// does: a finger has no other button.
  final VoidCallback? onShortcut;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTertiaryTapUp: onShortcut == null ? null : (_) => onShortcut!(),
    child: Tooltip(
      key: tooltipKey,
      message: tooltip,
      positionDelegate: _StatusBarAxis.tooltipPositionOf(context),
      textAlign: TextAlign.center,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        // The keyboard stays with the focused application.
        canRequestFocus: false,
        onTap: onTap,
        onSecondaryTap: onShortcut,
        onLongPress: onShortcut,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 4,
            vertical: 4,
          ).add(padding),
          // Centred in the thickness of the bar it stretches to.
          child: Center(widthFactor: 1, heightFactor: 1, child: child),
        ),
      ),
    ),
  );
}

/// Opens the Helm of the screen of [context], on [card] when given.
void _showHelmCard(BuildContext context, WidgetRef ref, HelmCard? card) {
  final overview = ref.read(
    overviewStateProvider(CurrentScreenId.of(context)).notifier,
  );
  if (card == null) {
    overview.showHelm();
  } else {
    overview.showHelmCard(card);
  }
}

/// The time, named by the full date; a click shows the notifications.
class _StatusClock extends HookConsumerWidget {
  const _StatusClock({required this.format, required this.padding});

  final ClockFormat format;
  final EdgeInsetsDirectional padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = useState(DateTime.now());
    ref.listen(nowDateTimeProvider, (prev, next) {
      if (prev?.minute != next.minute) now.value = next;
    });
    final locale = Localizations.localeOf(context).toString();
    return _StatusItem(
      tooltip: DateFormat.yMMMMEEEEd(locale).format(now.value),
      onTap: () => _showHelmCard(context, ref, HelmCard.notifications),
      padding: padding,
      child: switch (_StatusBarAxis.of(context)) {
        Axis.horizontal => Text(
          format.dateFormat(locale).format(now.value),
          // The notch, and the picker before it, keep their place as the
          // minutes pass.
          style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
        ),
        Axis.vertical => _VerticalClock(
          lines: format.verticalLines(now.value, locale),
        ),
      },
    );
  }
}

/// The time in a vertical bar: the hour above the minutes, in a monospace font
/// so they line up, then the half of the day, if any, at the same size.
class _VerticalClock extends ConsumerWidget {
  const _VerticalClock({required this.lines});

  final List<String> lines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fontFamily =
        ref.watch(monospaceFontFamilyProvider).value ??
        fallbackMonospaceFontFamily;
    final fontSize = DefaultTextStyle.of(context).style.fontSize!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final line in lines)
          // Some languages write the half of the day in a long word.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              line,
              style: TextStyle(
                fontFamily: fontFamily,
                fontSize: fontSize * 1.4,
                height: 1.15,
              ),
            ),
          ),
      ],
    );
  }
}

/// How much a scroll step changes the volume.
const _volumeStep = 0.05;

/// How long a requested volume stands for the device's, which follows late.
const _pendingVolumeDuration = Duration(milliseconds: 500);

/// A sound device's volume: scrolling changes it, a click shows the Volume
/// card, and a middle or secondary click mutes it.
class _AudioStatusItem extends HookConsumerWidget {
  const _AudioStatusItem({
    required this.device,
    required this.volume,
    required this.mute,
    required this.icon,
    required this.setVolume,
    required this.setMute,
    this.users,
  });

  /// What tells the device from another one.
  final String device;
  final double volume;
  final bool mute;
  final IconData icon;
  final ValueChanged<double> setVolume;
  final void Function(bool mute) setMute;

  /// Who uses the device, named first in the tooltip.
  final String? users;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tooltipKey = useMemoized(GlobalKey<TooltipState>.new);
    // The volume last asked for, which the next step starts from.
    final pending = useMemoized(
      () => ObjectRef<({double volume, DateTime time})?>(null),
      [device],
    );
    final l10n = context.l10n;

    void showTooltip() => tooltipKey.currentState?.ensureTooltipVisible();

    void step(int direction) {
      final now = DateTime.now();
      final from = switch (pending.value) {
        (volume: final pendingVolume, :final time)
            when now.difference(time) < _pendingVolumeDuration =>
          pendingVolume,
        _ => volume,
      };
      // Down lowers it. Never past 100%, nor back to it from above.
      final to = direction > 0
          ? max<double>(0, from - _volumeStep)
          : max(from, min<double>(1, from + _volumeStep));
      pending.value = (volume: to, time: now);
      if (direction < 0 && mute) setMute(false);
      if (to != from) setVolume(to);
      showTooltip();
    }

    return ScrollStepper(
      onStep: step,
      child: _StatusItem(
        tooltipKey: tooltipKey,
        tooltip: [
          ?users,
          [
            if (mute) l10n.muted,
            l10n.percentValue((volume * 100).round()),
          ].join(' · '),
        ].join('\n'),
        onTap: () => _showHelmCard(context, ref, HelmCard.volume),
        onShortcut: () {
          setMute(!mute);
          // The press hid it.
          showTooltip();
        },
        child: ShellIcon(icon),
      ),
    );
  }
}

/// The output's volume.
class _VolumeStatusIcon extends ConsumerWidget {
  const _VolumeStatusIcon();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The default sink is only known once the server and its sinks are.
    final isAudioReady =
        ref.watch(pulseServerInfoProvider.select((info) => info.hasValue)) &&
        ref.watch(pulseSinkListProvider.select((sinks) => sinks.hasValue));
    if (!isAudioReady) return const SizedBox.shrink();
    final sink = ref.watch(defaultPulseSinkProvider);
    if (sink == null) return const SizedBox.shrink();
    final client = ref.read(pulseClientProvider.notifier);
    return _AudioStatusItem(
      device: sink.name,
      volume: sink.volume,
      mute: sink.mute,
      setVolume: (volume) => client.setSinkVolume(sink.name, volume),
      setMute: (mute) => client.setSinkMute(sink.name, mute),
      icon: switch (sink.volume) {
        _ when sink.mute => MdiIcons.volumeOff,
        <= 0 => MdiIcons.volumeOff,
        < 1 / 3 => MdiIcons.volumeLow,
        < 2 / 3 => MdiIcons.volumeMedium,
        _ => MdiIcons.volumeHigh,
      },
    );
  }
}

/// The microphone, while an application records from it, muted or not.
class _MicrophoneStatusIcon extends ConsumerWidget {
  const _MicrophoneStatusIcon();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recording = ref.watch(activeRecordingProvider);
    if (recording == null) return const SizedBox.shrink();
    final (:source, :applications) = recording;
    final client = ref.read(pulseClientProvider.notifier);
    return _AudioStatusItem(
      device: source.name,
      volume: source.volume,
      mute: source.mute,
      users: applications.isEmpty ? null : applications.join(', '),
      setVolume: (volume) => client.setSourceVolume(source.name, volume),
      setMute: (mute) => client.setSourceMute(source.name, mute),
      icon: source.mute ? MdiIcons.microphoneOff : MdiIcons.microphone,
    );
  }
}

/// The screen's brightness, on a machine whose backlight the compositor
/// drives: scrolling changes it and a click shows the Display card. It has no
/// short path.
class _BrightnessStatusIcon extends HookConsumerWidget {
  const _BrightnessStatusIcon();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tooltipKey = useMemoized(GlobalKey<TooltipState>.new);
    final brightness = ref.watch(displayBrightnessProvider);
    if (brightness == null) return const SizedBox.shrink();

    void step(int direction) {
      // Read again: the level shows at once, before the compositor's echo.
      final from = ref.read(displayBrightnessProvider) ?? brightness;
      // Down lowers it, the compositor keeping the backlight on.
      final to = (from - direction * _brightnessStep).clamp(
        minUserBrightness,
        1.0,
      );
      if (to != from) ref.read(displayBrightnessProvider.notifier).set(to);
      tooltipKey.currentState?.ensureTooltipVisible();
    }

    return ScrollStepper(
      onStep: step,
      child: _StatusItem(
        tooltipKey: tooltipKey,
        tooltip: [
          context.l10n.brightness,
          context.l10n.percentValue((brightness * 100).round()),
        ].join(' · '),
        onTap: () => _showHelmCard(context, ref, HelmCard.display),
        child: ShellIcon(switch (brightness) {
          < 1 / 3 => MdiIcons.brightness5,
          < 2 / 3 => MdiIcons.brightness6,
          _ => MdiIcons.brightness7,
        }),
      ),
    );
  }
}

/// How much a scroll step changes the brightness.
const _brightnessStep = 0.05;

/// The battery's charge; a click shows the Battery card.
class _BatteryStatus extends ConsumerWidget {
  const _BatteryStatus({required this.showPercentage});

  final bool showPercentage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Hidden while loading, and on a machine without a system battery.
    final device = ref.watch(upowerBatteryDeviceProvider).value;
    if (device == null) return const SizedBox.shrink();
    return StreamBuilder(
      stream: device.propertiesChanged,
      builder: (context, _) {
        final percentage = context.l10n.percentValue(device.percentage);
        final status = batteryStatus(context, device);
        return _StatusItem(
          tooltip: [percentage, if (status.isNotEmpty) status].join('\n'),
          onTap: () => _showHelmCard(context, ref, HelmCard.battery),
          child: Flex(
            direction: _StatusBarAxis.of(context),
            mainAxisSize: MainAxisSize.min,
            spacing: 2,
            children: [
              ShellIcon(systemBatteryIconData(device)),
              if (showPercentage) Text(percentage),
            ],
          ),
        );
      },
    );
  }
}

/// The active keyboard layout's short label (`US`), only when several are
/// configured. A click shows the Helm, which has no card for it, and a middle
/// or secondary click switches to the next layout.
class _KeyboardLayoutStatus extends HookConsumerWidget {
  const _KeyboardLayoutStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tooltipKey = useMemoized(GlobalKey<TooltipState>.new);
    final active = ref.watch(activeKeyboardLayoutProvider);
    if (active == null || active.count < 2) return const SizedBox.shrink();
    final entries = parseKeyboardLayouts(
      ref.watch(jsonValueByPathProvider('keyboard.layout')) as String?,
    );
    // The configured entry, or the xkb name while the settings and the
    // compositor's keymap disagree.
    final label = active.index < entries.length
        ? keyboardLayoutLabel(entries[active.index])
        : active.name;
    return _StatusItem(
      tooltipKey: tooltipKey,
      tooltip: active.name,
      onTap: () => _showHelmCard(context, ref, null),
      onShortcut: () {
        unawaited(
          ref
              .read(platformManagerProvider.notifier)
              .request(const SwitchKeyboardLayoutRequest()),
        );
        // The press hid it.
        tooltipKey.currentState?.ensureTooltipVisible();
      },
      child: Text(label),
    );
  }
}

/// The network devices of [type], by address.
Iterable<String> _networkDevices(
  WidgetRef ref,
  NetworkManagerDeviceType type,
) => (ref.watch(nmDevicesProvider).value ?? const <String>[]).where(
  (address) => ref.read(nmDeviceProvider(address)).deviceType == type,
);

/// The wired device the status bar shows: the one that is connected, else one
/// that is connecting, else the first. Null without any.
({NetworkManagerDevice device, bool isConnected, bool isConnecting})?
_wiredDevice(WidgetRef ref) {
  final devices = [
    for (final address in _networkDevices(
      ref,
      NetworkManagerDeviceType.ethernet,
    ))
      ref.watch(nmDeviceProvider(address)),
  ];
  bool isConnected(NetworkManagerDevice device) =>
      device.state == NetworkManagerDeviceState.activated;
  bool isConnecting(NetworkManagerDevice device) =>
      activatingDeviceStates.contains(device.state);
  final device =
      devices.firstWhereOrNull(isConnected) ??
      devices.firstWhereOrNull(isConnecting) ??
      devices.firstOrNull;
  if (device == null) return null;
  return (
    device: device,
    isConnected: isConnected(device),
    isConnecting: isConnecting(device),
  );
}

String? _ip4Address(NetworkManagerDevice device) =>
    device.ip4Config?.addressData.firstOrNull?['address'] as String?;

/// The wired connection. Without one, it is only shown, as off, on a machine
/// that has no Wi-Fi to connect with. A click shows the Network card.
class _EthernetStatusIcon extends ConsumerWidget {
  const _EthernetStatusIcon();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wired = _wiredDevice(ref);
    if (wired == null) return const SizedBox.shrink();
    final (:device, :isConnected, :isConnecting) = wired;
    final isOff = !isConnected && !isConnecting;
    if (isOff &&
        _networkDevices(ref, NetworkManagerDeviceType.wifi).isNotEmpty) {
      return const SizedBox.shrink();
    }
    return _StatusItem(
      tooltip: ethernetStatusTooltip(context, device),
      onTap: () => _showHelmCard(context, ref, HelmCard.network),
      child: ShellIcon(isOff ? MdiIcons.ethernetOff : MdiIcons.ethernet),
    );
  }
}

/// The wired [device]'s state, and once connected its speed and address.
String ethernetStatusTooltip(
  BuildContext context,
  NetworkManagerDevice device,
) {
  final isConnected = device.state == NetworkManagerDeviceState.activated;
  final speed = isConnected ? device.wired?.speed ?? 0 : 0;
  return [
    context.l10n.ethernet,
    [
      deviceStateLabel(context.l10n, device.state),
      if (speed >= 1000)
        context.measurement(
          speed / 1000,
          'Gb/s',
          decimalDigits: speed % 1000 == 0 ? 0 : 1,
        )
      else if (speed > 0)
        context.measurement(speed, 'Mb/s'),
    ].join(' · '),
    if (isConnected) ?_ip4Address(device),
  ].join('\n');
}

/// The connection of the first Wi-Fi device: the strength of its access
/// point, or that it is off. Hidden without a Wi-Fi device. A click shows the
/// networks in range.
class _WifiStatusIcon extends ConsumerWidget {
  const _WifiStatusIcon({required this.yieldsToEthernet});

  /// Whether a wired connection, shown on its own, hides it while it has none.
  final bool yieldsToEthernet;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final address = _networkDevices(
      ref,
      NetworkManagerDeviceType.wifi,
    ).firstOrNull;
    if (address == null) return const SizedBox.shrink();
    final device = ref.watch(nmDeviceProvider(address));
    final accessPoint = device.wireless?.activeAccessPoint;
    void showNetworks() => _showHelmCard(context, ref, HelmCard.wifi);
    if (accessPoint == null) {
      if (yieldsToEthernet && _wiredDevice(ref)?.isConnected == true) {
        return const SizedBox.shrink();
      }
      final isRadioOn =
          ref.watch(nmClientProvider).value?.wirelessEnabled ?? true;
      return _StatusItem(
        tooltip: isRadioOn
            ? deviceSummary(context.l10n, device)
            : context.l10n.wifiIsOff,
        onTap: showNetworks,
        child: const ShellIcon(MdiIcons.wifiOff),
      );
    }
    // The device does not report its access point's strength changes.
    return StreamBuilder(
      stream: accessPoint.propertiesChanged,
      builder: (context, _) => _StatusItem(
        tooltip: wifiStatusTooltip(context, device, accessPoint),
        onTap: showNetworks,
        child: AccessPointIcon(accessPoint: accessPoint),
      ),
    );
  }
}

/// The network [device] is on, its signal and band, and its address.
String wifiStatusTooltip(
  BuildContext context,
  NetworkManagerDevice device,
  NetworkManagerAccessPoint accessPoint,
) {
  final band = wifiBand(accessPoint.frequency);
  return [
    deviceSummary(context.l10n, device),
    [
      context.l10n.percentValue(accessPoint.strength),
      context.measurement(band, 'GHz', decimalDigits: band == 2.4 ? 1 : 0),
    ].join(' · '),
    ?_ip4Address(device),
  ].join('\n');
}
