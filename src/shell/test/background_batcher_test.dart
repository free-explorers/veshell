import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shell/shared/util/background_batcher.dart';

/// Set where [_double] runs: each isolate has its own.
bool _ranHere = false;

int _double(int value) {
  _ranHere = true;
  return value * 2;
}

int _failOnThree(int value) =>
    value == 3 ? throw StateError('three') : value * 2;

int _slowOnThree(int value) {
  if (value == 3) sleep(const Duration(seconds: 1));
  return value * 2;
}

void main() {
  test('every input gets its own result, off this isolate', () async {
    final batcher = BackgroundBatcher(_double, batchSize: 4);
    final results = await Future.wait([
      for (var i = 0; i < 10; i++) batcher.run(i),
    ]);
    expect(results, [for (var i = 0; i < 10; i++) i * 2]);
    expect(_ranHere, isFalse);
    // It serves again once idle.
    expect(await batcher.run(21), 42);
  });

  test('a failure is reported, and later batches still run', () async {
    final batcher = BackgroundBatcher(_failOnThree, batchSize: 1);
    final failing = expectLater(batcher.run(3), throwsStateError);
    final next = batcher.run(4);
    await failing;
    expect(await next, 8);
    expect(await batcher.run(5), 10);
  });

  test('a slow input does not hold up the others', () async {
    final batcher = BackgroundBatcher(_slowOnThree, batchSize: 1);
    var slowDone = false;
    final slow = batcher.run(3).whenComplete(() => slowDone = true);
    expect(await Future.wait([batcher.run(4), batcher.run(5)]), [8, 10]);
    expect(slowDone, isFalse);
    expect(await slow, 6);
  });

  test('a stuck batch times out, and the next one runs', () async {
    final batcher = BackgroundBatcher(
      _slowOnThree,
      batchSize: 1,
      parallelism: 1,
      timeout: const Duration(milliseconds: 500),
    );
    final stuck = expectLater(batcher.run(3), throwsA(isA<TimeoutException>()));
    final next = batcher.run(4);
    await stuck;
    expect(await next, 8);
  });
}
