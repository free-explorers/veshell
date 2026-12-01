import 'package:collection/collection.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:pulseaudio/pulseaudio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_server_info.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_source_list.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_source_output_list.dart';

part 'active_recording.g.dart';

/// A microphone in use, and the names of the applications recording from it.
typedef ActiveRecording = ({
  PulseAudioSource source,
  IList<String> applications,
});

/// The microphone being recorded, the default one when several are; null when
/// none is.
///
/// A paused stream does not record, nor does a level meter, and what captures
/// the sound of an output does not listen to a microphone.
@riverpod
ActiveRecording? activeRecording(Ref ref) {
  final outputs = ref.watch(pulseSourceOutputListProvider).value;
  final sources = ref.watch(pulseSourceListProvider).value;
  if (outputs == null || sources == null) return null;
  final recording = outputs
      .where((output) => !output.corked && !output.isPeakDetect)
      .groupListsBy((output) => output.sourceIndex);
  final recorded = sources.where(
    (source) => !source.isMonitor && recording.containsKey(source.index),
  );
  final defaultName = ref.watch(
    pulseServerInfoProvider.select((info) => info.value?.defaultSourceName),
  );
  final source =
      recorded.firstWhereOrNull((source) => source.name == defaultName) ??
      recorded.firstOrNull;
  if (source == null) return null;
  return (
    source: source,
    applications: recording[source.index]!
        .map((output) => output.applicationName ?? output.name)
        .where((name) => name.isNotEmpty)
        .toSet()
        .toIList(),
  );
}
