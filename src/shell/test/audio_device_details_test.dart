import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulseaudio/pulseaudio.dart';
import 'package:shell/l10n/app_localizations.dart';
import 'package:shell/shared/pulseaudio/model/audio_device_details.dart';
import 'package:shell/shared/pulseaudio/model/bluetooth_audio_mode.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  test('an HDMI output: its connection, format and volume', () {
    expect(
      audioDeviceDetails(
        l10n,
        name: 'alsa_output.pci-0000_03_00.1.hdmi-stereo',
        properties: {'device.bus': 'pci', 'device.profile.name': 'hdmi-stereo'},
        channels: 2,
        sampleRate: 48000,
        volume: 0.8,
      ),
      'HDMI · Stereo 48 kHz · 80%',
    );
  });

  test('a muted USB microphone at 44.1 kHz', () {
    expect(
      audioDeviceDetails(
        l10n,
        name: 'alsa_input.usb-mic.mono-fallback',
        properties: {'device.bus': 'usb'},
        channels: 1,
        sampleRate: 44100,
        volume: 1,
        mute: true,
      ),
      'USB · Mono 44.1 kHz · Muted',
    );
  });

  test('a device without bus or format says its volume', () {
    expect(
      audioDeviceDetails(l10n, name: 'null', properties: {}, volume: 0.25),
      '25%',
    );
  });

  test('a Bluetooth headset: codec and mode instead of the format', () {
    expect(
      audioDeviceDetails(
        l10n,
        name: 'bluez_output.14_3F_A6_10_79_DB.1',
        properties: {'device.bus': 'bluetooth', 'api.bluez5.codec': 'ldac'},
        channels: 2,
        sampleRate: 48000,
        volume: 0.25,
        mode: BluetoothAudioMode.highQuality,
      ),
      'Bluetooth · LDAC · High quality · 25%',
    );
  });

  test('a reason replaces the volume', () {
    expect(
      audioDeviceDetails(
        l10n,
        name: 'bluez_sink.11_22.handsfree_head_unit',
        properties: {'device.bus': 'bluetooth', 'bluetooth.codec': 'mSBC'},
        volume: 0.3,
        mode: BluetoothAudioMode.headset,
        status: l10n.bluetoothMicrophoneUsedBy('Firefox'),
      ),
      'Bluetooth · mSBC · Headset mode · microphone used by Firefox',
    );
  });

  test('the codec of a PipeWire profile, from its description', () {
    PulseAudioCardProfile profile(String description) => PulseAudioCardProfile(
      name: 'p',
      description: description,
      sinks: 1,
      sources: 0,
      priority: 0,
      available: true,
    );
    expect(
      bluetoothProfileCodec(profile('Headset Head Unit (HSP/HFP, codec MSBC)')),
      'mSBC',
    );
    expect(
      bluetoothProfileCodec(
        profile('High Fidelity Playback (A2DP Sink, codec SBC-XQ)'),
      ),
      'SBC-XQ',
    );
    expect(bluetoothProfileCodec(profile('Handsfree Head Unit (HFP)')), isNull);
  });
}
