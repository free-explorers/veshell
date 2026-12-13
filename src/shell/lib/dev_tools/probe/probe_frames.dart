import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';

/// Records the engine's frame timings between [start] and [stop], for
/// `veshell-probe frames`: how long each frame took to build (the UI thread:
/// build, layout, paint) and to rasterize (the raster thread: the GPU's
/// commands), and how many frames missed the display's refresh.
///
/// Meaningful in profile builds: a debug build runs unoptimized code with
/// assertions on.
class ProbeFrames {
  ProbeFrames._();

  static final ProbeFrames instance = ProbeFrames._();

  final _timings = <ui.FrameTiming>[];
  bool _recording = false;
  bool _listening = false;
  late DateTime _startedAt;

  Map<String, Object?> start() {
    _timings.clear();
    _recording = true;
    _startedAt = DateTime.now();
    if (!_listening) {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
      _listening = true;
    }
    return {'recording': true};
  }

  Future<Map<String, Object?>> stop() async {
    if (!_recording) {
      return {'recording': false, 'frames': 0};
    }
    final elapsed = DateTime.now().difference(_startedAt);
    // Timings arrive in batches (every 100 ms outside release builds): wait
    // for the last frames recorded.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    _recording = false;
    final report = summarize(
      _timings,
      elapsed: elapsed,
      refreshRate: _refreshRate(),
    );
    _timings.clear();
    return report;
  }

  void _onTimings(List<ui.FrameTiming> timings) {
    if (_recording) {
      _timings.addAll(timings);
    }
  }

  static double _refreshRate() {
    final displays = ui.PlatformDispatcher.instance.displays;
    final rate = displays.isEmpty ? 0.0 : displays.first.refreshRate;
    return rate > 0 ? rate : 60;
  }

  /// The report of [timings], recorded over [elapsed] on a display refreshed
  /// [refreshRate] times a second: frame count and rate, then the
  /// percentiles of each phase, in milliseconds.
  static Map<String, Object?> summarize(
    List<ui.FrameTiming> timings, {
    required Duration elapsed,
    required double refreshRate,
  }) {
    final budget = 1000 / refreshRate;
    double ms(Duration duration) => duration.inMicroseconds / 1000;
    final build = [for (final t in timings) ms(t.buildDuration)];
    final raster = [for (final t in timings) ms(t.rasterDuration)];
    final total = [for (final t in timings) ms(t.totalSpan)];
    final seconds = elapsed.inMicroseconds / 1e6;
    return {
      'frames': timings.length,
      'seconds': _round(seconds),
      'fps': _round(seconds > 0 ? timings.length / seconds : 0),
      'refreshRate': _round(refreshRate),
      'budgetMs': _round(budget),
      'buildMs': percentiles(build),
      'rasterMs': percentiles(raster),
      'totalMs': percentiles(total),
      // A phase longer than a refresh cannot keep up with the display.
      'slowBuild': build.where((value) => value > budget).length,
      'slowRaster': raster.where((value) => value > budget).length,
    };
  }

  /// The median, 90th and 99th percentiles, maximum and mean of [values].
  static Map<String, double> percentiles(List<double> values) {
    if (values.isEmpty) {
      return const {};
    }
    final sorted = [...values]..sort();
    double at(double fraction) =>
        sorted[math.min(sorted.length - 1, (fraction * sorted.length).floor())];
    return {
      'p50': _round(at(0.5)),
      'p90': _round(at(0.9)),
      'p99': _round(at(0.99)),
      'max': _round(sorted.last),
      'mean': _round(sorted.reduce((a, b) => a + b) / sorted.length),
    };
  }

  static double _round(double value) => (value * 100).roundToDouble() / 100;
}
