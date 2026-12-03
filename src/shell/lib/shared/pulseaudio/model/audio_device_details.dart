import 'package:intl/intl.dart';
import 'package:pulseaudio/pulseaudio.dart';
import 'package:shell/l10n/app_localizations.dart';
import 'package:shell/shared/pulseaudio/model/bluetooth_audio_mode.dart';

/// How a device is connected, when it says: `Bluetooth`, `HDMI` or `USB`.
///
/// HDMI goes before the bus, which is the graphics card's (`pci`).
String? audioConnection(Map<String, String> properties, String name) {
  final bus = properties['device.bus'];
  if (bus == 'bluetooth') return 'Bluetooth';
  final profile = properties['device.profile.name'] ?? '';
  if ('$name $profile'.toLowerCase().contains('hdmi')) return 'HDMI';
  if (bus == 'usb') return 'USB';
  return null;
}

/// The Bluetooth codec of a device: `api.bluez5.codec` with PipeWire,
/// `bluetooth.codec` with PulseAudio.
String? bluetoothCodec(Map<String, String> properties) {
  final codec = properties['api.bluez5.codec'] ?? properties['bluetooth.codec'];
  return codec == null ? null : bluetoothCodecName(codec);
}

/// The codec a profile of a Bluetooth card uses, from its description:
/// PipeWire's ends with `codec LDAC)`.
String? bluetoothProfileCodec(PulseAudioCardProfile profile) {
  final match = RegExp(r'codec ([^),]+)\)').firstMatch(profile.description);
  return match == null ? null : bluetoothCodecName(match.group(1)!);
}

const _codecNames = {
  'sbc': 'SBC',
  'sbc_xq': 'SBC-XQ',
  'msbc': 'mSBC',
  'cvsd': 'CVSD',
  'aac': 'AAC',
  'aac_eld': 'AAC-ELD',
  'ldac': 'LDAC',
  'aptx': 'aptX',
  'aptx_hd': 'aptX HD',
  'aptx_ll': 'aptX LL',
  'aptx_ll_duplex': 'aptX LL',
  'faststream': 'FastStream',
  'faststream_duplex': 'FastStream',
  'lc3': 'LC3',
  'lc3plus_h3': 'LC3plus',
  'lc3_swb': 'LC3-SWB',
  'opus_05': 'Opus',
  'opus_g': 'Opus',
};

/// A codec's usual name, from how PipeWire or PulseAudio names it.
String bluetoothCodecName(String codec) =>
    _codecNames[codec.toLowerCase().replaceAll('-', '_')] ?? codec;

/// The channels and sample rate of a device: `Stereo 48 kHz`.
String? audioFormat(
  AppLocalizations l10n, {
  required int channels,
  required int sampleRate,
}) {
  if (channels <= 0) return null;
  final layout = switch (channels) {
    1 => l10n.audioMono,
    2 => l10n.audioStereo,
    _ => l10n.audioChannels(channels),
  };
  if (sampleRate <= 0) return layout;
  final kilohertz = NumberFormat.decimalPattern(
    l10n.localeName,
  ).format(sampleRate / 1000);
  return '$layout ${l10n.valueWithUnit(kilohertz, 'kHz')}';
}

/// The detail line of a device in the audio pickers: how it is connected,
/// what it carries (a Bluetooth device's codec and mode, another's format),
/// then its volume, or [status] in its place.
String audioDeviceDetails(
  AppLocalizations l10n, {
  required String name,
  required Map<String, String> properties,
  int channels = 0,
  int sampleRate = 0,
  double? volume,
  bool mute = false,
  BluetoothAudioMode? mode,
  String? codec,
  String? status,
}) {
  final bluetooth = properties['device.bus'] == 'bluetooth' || mode != null;
  return [
    audioConnection(properties, name) ?? (bluetooth ? 'Bluetooth' : null),
    if (bluetooth)
      codec ?? bluetoothCodec(properties)
    else
      audioFormat(l10n, channels: channels, sampleRate: sampleRate),
    switch (mode) {
      BluetoothAudioMode.highQuality => l10n.bluetoothModeHighQuality,
      BluetoothAudioMode.headset => l10n.bluetoothModeHeadset,
      null => null,
    },
    status ??
        switch (volume) {
          null => null,
          _ when mute => l10n.muted,
          final volume => l10n.percentValue((volume * 100).round()),
        },
  ].nonNulls.join(' · ');
}
