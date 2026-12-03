import 'package:flutter_test/flutter_test.dart';
import 'package:pulseaudio/pulseaudio.dart';
import 'package:shell/shared/pulseaudio/model/bluetooth_audio_mode.dart';

PulseAudioCardProfile _profile(
  String name, {
  int sinks = 1,
  int sources = 0,
  int priority = 0,
  bool available = true,
}) => PulseAudioCardProfile(
  name: name,
  description: name,
  sinks: sinks,
  sources: sources,
  priority: priority,
  available: available,
);

PulseAudioSink _sink(int index, String name, {int? card}) => PulseAudioSink(
  index: index,
  name: name,
  description: name,
  mute: false,
  volume: 1,
  card: card,
);

PulseAudioSource _source(int index, String name, {int? card}) =>
    PulseAudioSource(
      index: index,
      name: name,
      description: name,
      mute: false,
      volume: 1,
      card: card,
    );

PulseAudioSourceOutput _recording(
  int sourceIndex,
  String application, {
  bool corked = false,
  bool isPeakDetect = false,
}) => PulseAudioSourceOutput(
  index: sourceIndex * 10,
  sourceIndex: sourceIndex,
  name: 'stream',
  applicationName: application,
  corked: corked,
  isPeakDetect: isPeakDetect,
);

/// A PipeWire headset: a profile per codec, the best of each mode wins.
final _pipewireHeadset = PulseAudioCard(
  index: 7,
  name: 'bluez_card.38_D5_18_BB_98_2F',
  description: 'Headset',
  bus: 'bluetooth',
  activeProfileName: 'a2dp-sink-aac',
  profiles: [
    _profile('off', sinks: 0),
    _profile('a2dp-sink-sbc', priority: 18),
    _profile('a2dp-sink-aac', priority: 19),
    _profile('headset-head-unit-cvsd', sources: 1, priority: 1),
    _profile('headset-head-unit', sources: 1, priority: 2),
  ],
);

/// The PulseAudio headset of issue #350: high quality is unavailable.
final _pulseaudioHeadset = PulseAudioCard(
  index: 1,
  name: 'bluez_card.11_22_33_44_55_66',
  description: 'JBL',
  bus: 'bluetooth',
  activeProfileName: 'handsfree_head_unit',
  profiles: [
    _profile('a2dp_sink', priority: 40, available: false),
    _profile('handsfree_head_unit', sources: 1, priority: 30),
    _profile('off', sinks: 0),
  ],
);

final _soundCard = PulseAudioCard(
  index: 0,
  name: 'alsa_card.pci-0000_00_1f.3',
  bus: 'pci',
  activeProfileName: 'HiFi',
  profiles: [_profile('HiFi'), _profile('a2dp_sink_lookalike')],
);

void main() {
  group('BluetoothAudioMode.ofProfile', () {
    test('recognizes PulseAudio and PipeWire profile names', () {
      for (final (name, mode) in [
        ('a2dp_sink', BluetoothAudioMode.highQuality),
        ('a2dp-sink-aac', BluetoothAudioMode.highQuality),
        ('headset_head_unit', BluetoothAudioMode.headset),
        ('handsfree_head_unit', BluetoothAudioMode.headset),
        ('headset-head-unit-msbc', BluetoothAudioMode.headset),
        ('off', null),
        ('bap-sink', null),
      ]) {
        expect(
          BluetoothAudioMode.ofProfile(_profile(name)),
          mode,
          reason: name,
        );
      }
    });
  });

  group('audioOutputEntries', () {
    test('follows a headset with its other mode, the best profile of it', () {
      final speaker = _sink(1, 'speaker', card: 0);
      final headset = _sink(2, 'bluez_output.38_D5_18_BB_98_2F.1', card: 7);
      final entries = audioOutputEntries(
        [speaker, headset],
        [_soundCard, _pipewireHeadset],
      );
      expect(entries, hasLength(3));
      expect(entries[0], isA<SinkOutputEntry>());
      expect((entries[0] as SinkOutputEntry).mode, isNull);
      expect(
        (entries[1] as SinkOutputEntry).mode,
        BluetoothAudioMode.highQuality,
      );
      final other = entries[2] as ModeOutputEntry;
      expect(other.mode, BluetoothAudioMode.headset);
      expect(other.profile.name, 'headset-head-unit');
    });

    test('hides a mode that is unavailable', () {
      final headset = _sink(
        3,
        'bluez_sink.11_22_33_44_55_66.handsfree_head_unit',
        card: 1,
      );
      final entries = audioOutputEntries([headset], [_pulseaudioHeadset]);
      expect(entries, hasLength(1));
      expect(
        (entries.single as SinkOutputEntry).mode,
        BluetoothAudioMode.headset,
      );
    });

    test('offers the modes of a headset whose profile is off, last', () {
      final off = _pipewireHeadset.copyWith(activeProfileName: 'off');
      final entries = audioOutputEntries([_sink(1, 'speaker', card: 0)], [off]);
      expect(
        entries.skip(1).cast<ModeOutputEntry>().map((entry) => entry.mode),
        [BluetoothAudioMode.highQuality, BluetoothAudioMode.headset],
      );
    });
  });

  group('applicationsRecordingFrom', () {
    test('names the applications recording from the headset, once', () {
      final headset = _pulseaudioHeadset;
      final sources = [
        _source(
          5,
          'bluez_source.11_22_33_44_55_66.handsfree_head_unit',
          card: 1,
        ),
        _source(6, 'alsa_input.mic', card: 0),
      ];
      final outputs = [
        _recording(5, 'Firefox'),
        _recording(5, 'Firefox'),
        _recording(5, 'Meter', isPeakDetect: true),
        _recording(5, 'Paused', corked: true),
        _recording(6, 'Recorder'),
      ];
      expect(applicationsRecordingFrom(headset, sources, outputs), ['Firefox']);
    });

    test(
      'recognizes the cardless microphone PipeWire shows in high quality',
      () {
        final source = _source(8, 'bluez_input.38_D5_18_BB_98_2F.0');
        expect(
          _pipewireHeadset.owns(cardIndex: source.card, name: source.name),
          isTrue,
        );
        expect(
          _pulseaudioHeadset.owns(cardIndex: source.card, name: source.name),
          isFalse,
        );
        // PipeWire 1.6 separates the bytes of the address with colons.
        const colons = 'bluez_input.38:D5:18:BB:98:2F';
        expect(_pipewireHeadset.owns(cardIndex: null, name: colons), isTrue);
        // One that names another card belongs to that card.
        expect(_pipewireHeadset.owns(cardIndex: 3, name: colons), isFalse);
      },
    );
  });
}
