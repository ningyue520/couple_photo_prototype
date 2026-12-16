import 'dart:math' as math;

import 'package:flutter/physics.dart';

/// Track only the last continuous direction. Pauses and reversals discard
/// momentum from earlier in the drag.
class FlipGesture {
  final _samples = <({Duration time, double y})>[];

  static double travel(double height) => math.max(1.0, height * .38);

  void begin(Duration time, double y) {
    _samples.clear();
    _samples.add((time: time, y: y));
  }

  void sample(Duration time, double y) {
    if (_samples.isEmpty || time < _samples.last.time) {
      begin(time, y);
      return;
    }
    final last = _samples.last;
    if (last.y == y) return;
    if (_samples.length > 1 &&
        (y - last.y) * (last.y - _samples[_samples.length - 2].y) < 0) {
      begin(last.time, last.y);
    }
    _samples.add((time: time, y: y));
    while (_samples.length > 1 &&
        (time - _samples.first.time).inMicroseconds > 60000) {
      _samples.removeAt(0);
    }
  }

  double velocity(Duration up) {
    if (_samples.length < 2 ||
        (up - _samples.last.time).inMicroseconds >= 80000) {
      return 0;
    }
    final distance = _samples.last.y - _samples.first.y;
    final micros = (_samples.last.time - _samples.first.time).inMicroseconds;
    if (micros <= 0 || distance.abs() < 8) return 0;
    return distance * Duration.microsecondsPerSecond / micros;
  }

  static bool target(double progress, bool fromBack, double vy, double span) {
    final threshold = (span * 1.25).clamp(300.0, 560.0);
    if (vy.abs() >= threshold) return vy < 0;
    return fromBack ? progress > .58 : progress >= .42;
  }

  /// Apply resistance only on approach. No overscroll debt on reversal.
  static double drag(double progress, double delta) {
    final start = delta >= 0 ? progress : 1 - progress;
    final end = start + delta.abs();
    final value = end <= .92
        ? end
        : 1 -
              (1 - math.max(.92, start)) *
                  math.exp(-(end - math.max(.92, start)) / .08);
    return delta >= 0 ? value : 1 - value;
  }

  static ScrollSpringSimulation settle(
    double start,
    double end,
    double velocity,
  ) {
    const omega = 32.0;
    final limit = (end - start).abs() * omega;
    return ScrollSpringSimulation(
      const SpringDescription(
        mass: 1,
        stiffness: omega * omega,
        damping: 2 * omega,
      ),
      start,
      end,
      end > start ? velocity.clamp(0.0, limit) : velocity.clamp(-limit, 0.0),
    );
  }
}
