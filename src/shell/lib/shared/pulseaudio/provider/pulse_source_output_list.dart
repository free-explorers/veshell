import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:pulseaudio/pulseaudio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_audio.dart';

part 'pulse_source_output_list.g.dart';

/// The streams recording from a source.
@Riverpod(keepAlive: true)
class PulseSourceOutputList extends _$PulseSourceOutputList {
  @override
  Future<IList<PulseAudioSourceOutput>> build() async {
    final client = await ref.watch(pulseClientProvider.future);
    final outputByIndex = <int, PulseAudioSourceOutput>{};

    // Events received while the initial list is loading are at least as
    // recent as that list, so the list must not undo them.
    var loaded = false;
    final changedWhileLoading = <int>{};

    void publish(int index) {
      if (loaded) {
        state = AsyncValue.data(outputByIndex.values.toIList());
      } else {
        changedWhileLoading.add(index);
      }
    }

    final changedSubscription = client.onSourceOutputChanged.listen((output) {
      outputByIndex[output.index] = output;
      publish(output.index);
    });
    final removedSubscription = client.onSourceOutputRemoved.listen((index) {
      outputByIndex.remove(index);
      publish(index);
    });
    ref
      ..onDispose(changedSubscription.cancel)
      ..onDispose(removedSubscription.cancel);

    for (final output in await client.getSourceOutputList()) {
      if (!changedWhileLoading.contains(output.index)) {
        outputByIndex[output.index] = output;
      }
    }
    loaded = true;
    return outputByIndex.values.toIList();
  }
}
