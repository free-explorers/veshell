import 'package:collection/collection.dart';
import 'package:pulseaudio/pulseaudio.dart';

/// How a Bluetooth headset is used: it cannot play in high quality and
/// record at once, so it is in one mode or the other.
enum BluetoothAudioMode {
  /// High quality playback, without the microphone (A2DP).
  highQuality,

  /// Playback in lower quality, with the microphone (HSP/HFP).
  headset;

  /// The mode a profile of a Bluetooth card is in, null for any other
  /// profile (off, LE Audio).
  ///
  /// PulseAudio names the profiles `a2dp_sink`, `headset_head_unit` and
  /// `handsfree_head_unit`; PipeWire `a2dp-sink` and `headset-head-unit`,
  /// with one profile per codec after them (`a2dp-sink-aac`, …).
  static BluetoothAudioMode? ofProfile(PulseAudioCardProfile profile) {
    final name = profile.name.replaceAll('_', '-');
    if (name.startsWith('a2dp-sink')) return highQuality;
    if (name.startsWith('headset-head-unit') ||
        name.startsWith('handsfree-head-unit')) {
      return headset;
    }
    return null;
  }
}

const _bluetoothCardPrefix = 'bluez_card.';

extension BluetoothCard on PulseAudioCard {
  bool get isBluetooth =>
      bus == 'bluetooth' || name.startsWith(_bluetoothCardPrefix);

  /// The mode of the active profile, null when the card is not a Bluetooth
  /// headset or its profile is neither mode.
  BluetoothAudioMode? get activeMode {
    if (!isBluetooth) return null;
    final active = profiles.firstWhereOrNull(
      (profile) => profile.name == activeProfileName,
    );
    return active == null ? null : BluetoothAudioMode.ofProfile(active);
  }

  /// The profile to activate for each mode the card can play in now: the
  /// available one with the highest priority, as the server would pick.
  Map<BluetoothAudioMode, PulseAudioCardProfile> get playbackModes {
    if (!isBluetooth) return const {};
    final modes = <BluetoothAudioMode, PulseAudioCardProfile>{};
    for (final profile in profiles) {
      final mode = BluetoothAudioMode.ofProfile(profile);
      if (mode == null || !profile.available || profile.sinks == 0) continue;
      final best = modes[mode];
      if (best == null || profile.priority > best.priority) {
        modes[mode] = profile;
      }
    }
    return modes;
  }

  /// Whether the sink or source named [name], on the card at [cardIndex],
  /// belongs to this card.
  ///
  /// One that names no card is recognized by the headset's address in its
  /// name, which may separate the bytes otherwise: `bluez_card.14_3F_…` and
  /// `bluez_input.14:3F:…`.
  bool owns({required int? cardIndex, required String name}) {
    if (cardIndex == index) return true;
    if (cardIndex != null ||
        !name.startsWith('bluez_') ||
        !this.name.startsWith(_bluetoothCardPrefix)) {
      return false;
    }
    final address = this.name.substring(_bluetoothCardPrefix.length);
    return address.isNotEmpty && name.replaceAll(':', '_').contains(address);
  }
}

/// An entry of the list of outputs to choose from.
sealed class AudioOutputEntry {
  const AudioOutputEntry();
}

/// An output that exists: choosing it makes it the default.
final class SinkOutputEntry extends AudioOutputEntry {
  const SinkOutputEntry(this.sink, {this.mode});

  final PulseAudioSink sink;

  /// The mode of its Bluetooth headset, null for any other output.
  final BluetoothAudioMode? mode;
}

/// A Bluetooth headset in a mode it is not in: choosing it switches the
/// headset to that mode and makes its output the default.
final class ModeOutputEntry extends AudioOutputEntry {
  const ModeOutputEntry(this.card, this.profile, this.mode);

  final PulseAudioCard card;
  final PulseAudioCardProfile profile;
  final BluetoothAudioMode mode;
}

/// The outputs to choose from: each of [sinks], and after a Bluetooth
/// headset's output, the other modes it can play in.
///
/// A headset without an output in [sinks], such as one whose profile is off,
/// comes last with the modes it can play in.
List<AudioOutputEntry> audioOutputEntries(
  List<PulseAudioSink> sinks,
  List<PulseAudioCard> cards,
) {
  final cardByIndex = {for (final card in cards) card.index: card};
  final listed = <int>{};
  final entries = <AudioOutputEntry>[];

  List<AudioOutputEntry> otherModes(PulseAudioCard card) => [
    for (final MapEntry(key: mode, value: profile)
        in card.playbackModes.entries)
      if (mode != card.activeMode) ModeOutputEntry(card, profile, mode),
  ];

  for (final sink in sinks) {
    final card = cardByIndex[sink.card];
    if (card == null || !card.isBluetooth) {
      entries.add(SinkOutputEntry(sink));
      continue;
    }
    entries.add(SinkOutputEntry(sink, mode: card.activeMode));
    // A card with several outputs lists its other modes once.
    if (listed.add(card.index)) entries.addAll(otherModes(card));
  }
  for (final card in cards) {
    if (card.isBluetooth && !listed.contains(card.index)) {
      entries.addAll(otherModes(card));
    }
  }
  return entries;
}

/// The applications recording from a microphone of [card], each named once.
///
/// A paused stream does not record, nor does a level meter.
List<String> applicationsRecordingFrom(
  PulseAudioCard card,
  List<PulseAudioSource> sources,
  List<PulseAudioSourceOutput> outputs,
) {
  final sourceIndices = {
    for (final source in sources)
      if (!source.isMonitor &&
          card.owns(cardIndex: source.card, name: source.name))
        source.index,
  };
  return outputs
      .where(
        (output) =>
            !output.corked &&
            !output.isPeakDetect &&
            sourceIndices.contains(output.sourceIndex),
      )
      .map((output) => output.applicationName ?? output.name)
      .where((name) => name.isNotEmpty)
      .toSet()
      .toList();
}
