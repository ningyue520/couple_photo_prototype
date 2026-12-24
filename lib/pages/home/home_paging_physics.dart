import 'package:material_ui/material_ui.dart';

/// Full-width home pages use this in place of PageView's spring snap.
class HomePagingPhysics extends PageScrollPhysics {
  const HomePagingPhysics({super.parent = const BouncingScrollPhysics()});

  @override
  HomePagingPhysics applyTo(ScrollPhysics? ancestor) =>
      HomePagingPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final width = position.viewportDimension;
    if (width <= 0) return null;
    final start = position.pixels;
    if (position.outOfRange ||
        (start == position.minScrollExtent && velocity <= 0) ||
        (start == position.maxScrollExtent && velocity >= 0)) {
      return super.createBallisticSimulation(position, velocity);
    }

    // Match PageScrollPhysics' destination, including reverse flicks.
    final bias = velocity.abs() > toleranceFor(position).velocity
        ? velocity.sign * 0.5
        : 0.0;
    final target = ((start / width + bias).round() * width).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final distance = target - start;
    if (distance == 0) return null;
    final duration = 0.15 + 0.03 * distance.abs() / width;
    return _PageSettle(start, distance, duration, velocity);
  }
}

/// Cubic Hermite interpolation with zero arrival velocity. Limiting the
/// starting tangent to three times average speed prevents overshoot.
class _PageSettle extends Simulation {
  _PageSettle(this.start, this.distance, this.duration, double velocity)
    : tangent = (velocity * duration / distance).clamp(0.0, 3.0);

  final double start;
  final double distance;
  final double duration;
  final double tangent;

  @override
  double x(double time) {
    final t = (time / duration).clamp(0.0, 1.0);
    final progress = t * t * (3 - 2 * t) + tangent * t * (1 - t) * (1 - t);
    return start + distance * progress;
  }

  @override
  double dx(double time) {
    final t = (time / duration).clamp(0.0, 1.0);
    return distance / duration * (1 - t) * (6 * t + tangent * (1 - 3 * t));
  }

  @override
  bool isDone(double time) => time >= duration;
}
