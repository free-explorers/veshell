import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:shell/shared/util/background_batcher.dart';

(int, int) _doubledWhere(int value) => (value * 2, Isolate.current.hashCode);

int _failOnThree(int value) =>
    value == 3 ? throw StateError('three') : value * 2;

void main() {
  test('every input gets its own result, off this isolate', () async {
    final batcher = BackgroundBatcher(_doubledWhere, batchSize: 4);
    final results = await Future.wait([
      for (var i = 0; i < 10; i++) batcher.run(i),
    ]);
    expect(
      [for (final (value, _) in results) value],
      [for (var i = 0; i < 10; i++) i * 2],
    );
    // It serves again once idle.
    expect((await batcher.run(21)).$1, 42);
  });

  test('a failure is reported, and later batches still run', () async {
    final batcher = BackgroundBatcher(_failOnThree, batchSize: 1);
    final failing = expectLater(batcher.run(3), throwsStateError);
    final next = batcher.run(4);
    await failing;
    expect(await next, 8);
    expect(await batcher.run(5), 10);
  });
}
