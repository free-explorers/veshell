import 'dart:async';
import 'dart:isolate';

/// Runs one computation over many inputs off the UI isolate: [batchSize]
/// inputs per isolate, [parallelism] isolates at a time.
///
/// An isolate per input costs the UI isolate more than it saves when they come
/// in a burst (every icon of the launcher): each one is spawned, answered and
/// closed there, and together they take every core of a small machine. Batches
/// also spread the results, and the work of showing them, over several frames.
class BackgroundBatcher<K, V> {
  BackgroundBatcher(
    this._compute, {
    this.batchSize = 8,
    this.parallelism = 2,
    this.timeout = const Duration(seconds: 10),
  });

  /// Sent to the isolates: a top-level or static function. One that throws
  /// fails its whole batch.
  final V Function(K input) _compute;

  final int batchSize;

  /// More than one, so that a slow input does not hold up all the others.
  final int parallelism;

  /// How long a batch may take before it fails with a [TimeoutException] and
  /// the next one runs: an input may never finish (a file on a stalled
  /// network mount).
  final Duration timeout;

  final _queue = <(K, Completer<V>)>[];
  int _running = 0;

  /// The result for [input], once its batch is done.
  Future<V> run(K input) {
    final completer = Completer<V>();
    _queue.add((input, completer));
    if (_running < parallelism) {
      _running++;
      // Later in this turn, so inputs added together share a batch.
      scheduleMicrotask(() => unawaited(_drain()));
    }
    return completer.future;
  }

  Future<void> _drain() async {
    while (_queue.isNotEmpty) {
      final batch = _queue.take(batchSize).toList();
      _queue.removeRange(0, batch.length);
      try {
        final computing = _computeAll(_compute, [
          for (final (input, _) in batch) input,
        ]);
        final results = await _withTimeout(computing);
        for (final (index, (_, completer)) in batch.indexed) {
          completer.complete(results[index]);
        }
      } on Object catch (error, stackTrace) {
        for (final (_, completer) in batch) {
          completer.completeError(error, stackTrace);
        }
      }
    }
    _running--;
  }

  /// [computing], or a [TimeoutException] after [timeout]. Like
  /// [Future.timeout], but its timer runs in the root zone: a widget test's
  /// zone would report it as pending.
  Future<T> _withTimeout<T>(Future<T> computing) {
    final result = Completer<T>();
    final timer = Zone.root.createTimer(timeout, () {
      if (!result.isCompleted) {
        result.completeError(TimeoutException('Batch abandoned', timeout));
      }
    });
    computing
        .then(
          (value) {
            if (!result.isCompleted) result.complete(value);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!result.isCompleted) result.completeError(error, stackTrace);
          },
        )
        .whenComplete(timer.cancel)
        .ignore();
    return result.future;
  }

  /// Static, so the closure sent to the isolate captures nothing else.
  static Future<List<V>> _computeAll<K, V>(
    V Function(K) compute,
    List<K> inputs,
  ) => Isolate.run(() => [for (final input in inputs) compute(input)]);
}
