import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:math' as math;

/// Runs one computation over many inputs off the UI isolate: [batchSize]
/// inputs per isolate, one isolate at a time.
///
/// An isolate per input costs the UI isolate more than it saves when they come
/// in a burst (every icon of the launcher): each one is spawned, answered and
/// closed there, and together they take every core of a small machine. Batches
/// also spread the results, and the work of showing them, over several frames.
class BackgroundBatcher<K, V> {
  BackgroundBatcher(this._compute, {this.batchSize = 8});

  /// Sent to the isolates: a top-level or static function. One that throws
  /// fails its whole batch.
  final V Function(K input) _compute;

  final int batchSize;

  final _queue = Queue<(K, Completer<V>)>();
  bool _running = false;

  /// The result for [input], once its batch is done.
  Future<V> run(K input) {
    final completer = Completer<V>();
    _queue.add((input, completer));
    if (!_running) {
      _running = true;
      // Later in this turn, so inputs added together share a batch.
      scheduleMicrotask(() => unawaited(_drain()));
    }
    return completer.future;
  }

  Future<void> _drain() async {
    while (_queue.isNotEmpty) {
      final batch = [
        for (var i = math.min(batchSize, _queue.length); i > 0; i--)
          _queue.removeFirst(),
      ];
      try {
        final results = await _computeAll(_compute, [
          for (final (input, _) in batch) input,
        ]);
        for (final (index, (_, completer)) in batch.indexed) {
          completer.complete(results[index]);
        }
      } on Object catch (error, stackTrace) {
        for (final (_, completer) in batch) {
          completer.completeError(error, stackTrace);
        }
      }
    }
    _running = false;
  }

  /// Static, so the closure sent to the isolate captures nothing else.
  static Future<List<V>> _computeAll<K, V>(
    V Function(K) compute,
    List<K> inputs,
  ) => Isolate.run(() => [for (final input in inputs) compute(input)]);
}
