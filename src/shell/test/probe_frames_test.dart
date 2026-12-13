import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:shell/dev_tools/probe/probe_frames.dart';

/// A frame that took [buildMs] to build and [rasterMs] to rasterize.
ui.FrameTiming _frame(int buildMs, int rasterMs) {
  const start = 1000000;
  final buildFinish = start + buildMs * 1000;
  return ui.FrameTiming(
    vsyncStart: start,
    buildStart: start,
    buildFinish: buildFinish,
    rasterStart: buildFinish,
    rasterFinish: buildFinish + rasterMs * 1000,
    rasterFinishWallTime: buildFinish + rasterMs * 1000,
  );
}

void main() {
  test('frame timings are summarized as percentiles and slow frames', () {
    final report = ProbeFrames.summarize(
      [for (var index = 1; index <= 10; index++) _frame(index, index * 2)],
      elapsed: const Duration(seconds: 2),
      refreshRate: 60,
    );
    expect(report['frames'], 10);
    expect(report['fps'], 5);
    expect(report['budgetMs'], 16.67);
    expect(report['buildMs'], {
      'p50': 6.0,
      'p90': 10.0,
      'p99': 10.0,
      'max': 10.0,
      'mean': 5.5,
    });
    // Raster times 2..20 ms: 18 and 20 exceed a 60 Hz refresh.
    expect(report['slowRaster'], 2);
    expect(report['slowBuild'], 0);
  });
}
