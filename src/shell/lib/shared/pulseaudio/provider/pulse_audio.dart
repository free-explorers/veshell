import 'dart:async';

import 'package:pulseaudio/pulseaudio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'pulse_audio.g.dart';

@Riverpod(keepAlive: true)
class PulseClient extends _$PulseClient {
  @override
  Future<PulseAudioClient> build() async {
    final client = PulseAudioClient();

    await client.initialize();

    ref.onDispose(() {
      print('provider dispose');
      client.dispose();
    });

    return client;
  }

  void setDefaultSink(String name) {
    state.value?.setDefaultSink(name);
  }

  /// Activates [profile] of [card] and makes the output it gives the
  /// default.
  ///
  /// A profile replaces the card's outputs with new ones, so the default is
  /// set on the first new output of the card, if one appears in time.
  Future<void> setCardProfileAsOutput(
    PulseAudioCard card,
    PulseAudioCardProfile profile,
  ) async {
    final client = state.value;
    if (client == null) return;
    final previous = {
      for (final sink in await client.getSinkList())
        if (sink.card == card.index) sink.index,
    };
    final output = client.onSinkChanged
        .firstWhere(
          (sink) => sink.card == card.index && !previous.contains(sink.index),
        )
        .timeout(const Duration(seconds: 5));
    await client.setCardProfile(card.name, profile.name);
    try {
      await client.setDefaultSink((await output).name);
    } on TimeoutException {
      // The profile gave no new output; the server keeps its default.
    }
  }

  void setDefaultSource(String name) {
    state.value?.setDefaultSource(name);
  }

  void setSinkVolume(String name, double value) {
    state.value?.setSinkVolume(name, value);
  }

  void setSinkMute(String name, bool value) {
    state.value?.setSinkMute(name, value);
  }

  void setSourceVolume(String name, double value) {
    state.value?.setSourceVolume(name, value);
  }

  void setSourceMute(String name, bool value) {
    state.value?.setSourceMute(name, value);
  }
}
