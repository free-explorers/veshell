import 'package:pulseaudio/pulseaudio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_audio.dart';

part 'pulse_card_list.g.dart';

/// The sound cards, kept up to date.
@Riverpod(keepAlive: true)
class PulseCardList extends _$PulseCardList {
  final _cardByIndex = <int, PulseAudioCard>{};

  @override
  Future<List<PulseAudioCard>> build() async {
    _cardByIndex.clear();
    final client = await ref.watch(pulseClientProvider.future);

    // Events received while the initial list is loading are at least as
    // recent as that list, so the list must not undo them.
    var loaded = false;
    final touchedWhileLoading = <int>{};

    final changedSubscription = client.onCardChanged.listen((card) {
      _cardByIndex[card.index] = card;
      if (!loaded) {
        touchedWhileLoading.add(card.index);
        return;
      }
      state = AsyncValue.data(_cardByIndex.values.toList());
    });
    final removedSubscription = client.onCardRemoved.listen((index) {
      _cardByIndex.remove(index);
      if (!loaded) {
        touchedWhileLoading.add(index);
        return;
      }
      state = AsyncValue.data(_cardByIndex.values.toList());
    });
    ref
      ..onDispose(changedSubscription.cancel)
      ..onDispose(removedSubscription.cancel);

    for (final card in await client.getCardList()) {
      if (touchedWhileLoading.contains(card.index)) continue;
      _cardByIndex[card.index] = card;
    }
    loaded = true;
    return _cardByIndex.values.toList();
  }
}
